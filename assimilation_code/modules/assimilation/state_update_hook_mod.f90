! DART software - Copyright UCAR. This open source software is provided
! by UCAR, "as is", without charge, subject to all terms of use at
! http://www.image.ucar.edu/DAReS/DART/DART_download

!> ailes: an external backend for filter_assim's state update: the state's probit transforms and the loop that,
!> for each observation, finds this task's state elements within the localization distance and regresses them (and
!> updates their spatially varying state-space inflation). A program that links DART as a library (ailes's les_da,
!> which runs it on GPUs) registers three C functions with dart_set_state_update_hook before calling filter;
!> without them DART uses its own transforms and loop.
!>
!>   begin   once per filter_assim: this task's state elements (their prior ensembles, inflation mean, sd and
!>           base, locations, quantities), each quantity's probit distribution and the settings the update uses.
!>           same_layout 1: the elements' locations and quantities are the last call's (DART keeps them between
!>           calls while the task's elements stay the same); the backend keeps its copies and may ignore them.
!>           The backend transforms the ensembles to probit space (normal: none; bounded normal rank histogram,
!>           probit_transform_mod with its default namelist) and decides which elements may be updated (the
!>           transform succeeded and, with missing values allowed, no member is missing);
!>   update  per assimilated observation, instead of get_close_state and the state update loop: its location,
!>           localization half-width and largest distance, the vertical normalization get_dist applies from it
!>           (its type's, with location_nml's special_vert_normalization), and its prior and increments in
!>           probit space;
!>   finish  once, instead of the inverse transforms: the analyses (an element no observation updated gets its
!>           prior back), the inflation, which elements any observation updated and which ones could be.
!>
!> qty_dist(q) is quantity q's distribution: 0 normal, 1 bounded normal rank histogram, plus 2 when bounded below
!> (qty_lower(q)) and 4 when bounded above (qty_upper(q)).
!>
!> The backend reproduces the loop for one group, the threed_sphere distance (exact trigonometry) and
!> Gaspari-Cohn localization, without obs-impact tables or sampling-error correction;
!> filter_assim stops with an error for any other setting.
!>
!> Batches (assim_tools_nml batch_observations, with dart_set_batch_hook as well): observations whose localization
!> footprints are disjoint (horizontal distance at least the sum of their largest distances, twice their
!> half-widths) cannot change each other's priors or a common state element or observation prior, so with a
!> deterministic filter they can be assimilated together in any order with the sequential loop's result.
!>
!>   obs_begin     after begin: this task's observations (their probit-space priors, locations, whether each
!>                 may be updated, global indices), which the backend then updates;
!>   schedule      every task, the same: the observations' horizontal locations, largest distances and whether
!>                 each is assimilated (DART QC 0); returns the assimilated ones in batches (order, the last
!>                 position of each batch). Within a batch, global order; a batch follows every earlier
!>                 observation it interacts with;
!>   get_obs       the current priors (probit space) of some of this task's observations, before their owner
!>                 computes their increments;
!>   update_batch  a batch's records (every task's, gathered): the state and observation-prior updates.
!>
!> The batch loop on the device (DATA_ASSIMILATION_PLAN.md §5.2.2 G6.1; dart_set_batch_device_hook, mode 1 or 2):
!>
!>   obs_all       after schedule, every task: every observation of the window (every task's, gathered) as
!>                 OBS_ALL_HEAD scalars and its probit-space and physical priors;
!>   run_batches   mode 1, every task, instead of the batch loop: the backend computes each batch's increments
!>                 itself (from every observation's prior, as the owner would) and updates its elements and every
!>                 observation's prior, with no record exchange. Mode 2 keeps the loop, and the backend checks the
!>                 records' increments against its own.
!>
!> The prior inflation on the backend (§5.2.2 G6.3a; dart_set_inflate_hook): filter_ensemble_inflate hands it this
!> task's copies, each element's quantity and each quantity's inflation distribution (QCEFF's probit_inflation),
!> and gets the members back inflated as its own loop does them (deterministic, not RTPS, one group).
!>
!> The advance without transposes (§5.2.2 G6.2; dart_set_advance_hook): filter's model advance hands the backend
!> this task's var-complete copies (DART's round-robin elements), which it exchanges directly with the members
!> (each member's analysis slices out, its prior slices back), instead of all_copies_to_all_vars, advance_state
!> and all_vars_to_all_copies.
!>
!> An ensemble-variational centre (DATA_ASSIMILATION_PLAN.md §5.3.1; with batches, and dart_set_envar_hook):
!>
!>   envar         after obs_begin, every task: this task's observations in physical space (their prior
!>                 ensembles before the probit transforms, values, error variances, locations, whether each is
!>                 assimilated as obs_begin's ok, global indices, their probit distributions as qty_dist's with
!>                 bounds: QCEFF's extended state), the default localization half-width (radians)
!>                 and the height vertical normalization (get_dist's metres per radian; 0 without vertical
!>                 localization). The backend computes its centre from the state's and the observations' priors;
!>                 at finish it may recentre the analyses on it.
!>
!> Forward operators by the members (DATA_ASSIMILATION_PLAN.md §4.3.1 P1; dart_set_fo_hook): for the types of
!> obs_kind_nml's use_precomputed_FOs_these_obs_types, at each prior evaluation (forward_operator_mod)
!>
!>   fo_window     every task, before its operators: its observations of those types as records (sequence key,
!>                 operator code, longitude and latitude in degrees, vertical, which_vert, type index, obs_def key,
!>                 5 values the backend fills, the observation's time in DART seconds), which the backend has the
!>                 members evaluate on their priors; for the prior, with this task's var-complete copies and the
!>                 prior inflation's copy (set_fo_inflation; 0 without), with which the backend inflates the
!>                 members' values (§4.3.2 P2: DART inflates the state before its own operators);
!>   fo_get        per observation: the members' values (for DART's copy indices) and statuses (0 good);
!>   fo_compare    mode 2: DART's own values and the members' for one observation (the backend's comparison);
!>   fo_done       every task, after its operators.
!>
!> mode 1: the members' values replace DART's operators for the prior; 2: DART computes and keeps its own (the
!> P1 gate). With posterior (§5.2.2 G6.3b, after the push hook has given the members their analyses) the posterior
!> operators go the same way; without it they are DART's own.
!>
!>   push          every task, before the posterior operators: this task's var-complete copies (the analyses),
!>                 which the backend sends the members now, so that the next advance sends none.
!>
!> The initial ensemble from the members (dart_set_input_hook): filter reads none of the members' copies from its
!> input file (the time and any inflation copies still come from there), and right after read_state hands the
!> backend this task's var-complete copies (DART's round-robin elements), whose members it fills from the members'
!> own initial states (each member's slice of this task's elements), instead of the file's.
!>
!> Each observation at its own time (DATA_ASSIMILATION_PLAN.md §4.3.2 P3; dart_set_fgat_hook): move_ahead's windows
!> end at the analysis time, (T - assimilation period, T], and before each advance
!>
!>   fgat_window   task 0: the next window's records of the precomputed types (as fo_window's), which the backend
!>                 sends the members, to evaluate each at its own time during the advance.

module state_update_hook_mod

use iso_c_binding, only : c_int, c_int64_t, c_double, c_funptr, c_f_procpointer, c_associated

implicit none
private

public :: dart_set_state_update_hook, state_update_hook_active, hook_begin, hook_update, hook_finish, &
          dart_set_batch_hook, batch_hook_active, hook_obs_begin, hook_schedule, hook_get_obs, hook_update_batch, &
          dart_set_envar_hook, envar_hook_active, hook_envar, &
          dart_set_fo_hook, fo_hook_mode, hook_fo_window, hook_fo_get, hook_fo_compare, hook_fo_done, &
          dart_set_batch_device_hook, batch_device_mode, hook_obs_all, hook_run_batches, &
          dart_set_advance_hook, advance_hook_active, hook_advance, &
          dart_set_inflate_hook, inflate_hook_active, hook_inflate, fo_hook_posterior, &
          dart_set_push_hook, push_hook_active, hook_push, &
          dart_set_input_hook, input_hook_active, hook_input, &
          dart_set_fgat_hook, fgat_hook_active, hook_fgat_window, set_fo_inflation, fo_inflation_copy

abstract interface
   subroutine begin_interface(ens_size, n, copies, inf_mean, inf_sd, ss_base, lon, lat, vloc, which_vert, kind, &
                              num_qty, qty_dist, qty_lower, qty_upper, horiz_only, varying_inflate, &
                              enhanced, inf_lower, inf_upper, sd_lower, sd_max_change, inflate_only, &
                              allow_missing, same_layout) bind(C)
      import :: c_int, c_int64_t, c_double
      integer(c_int),     value :: ens_size, num_qty
      integer(c_int64_t), value :: n
      real(c_double), intent(in) :: copies(*), inf_mean(*), inf_sd(*), ss_base(*), lon(*), lat(*), vloc(*)
      integer(c_int), intent(in) :: which_vert(*), kind(*), qty_dist(*)
      real(c_double), intent(in) :: qty_lower(*), qty_upper(*)
      integer(c_int), value      :: horiz_only, varying_inflate, enhanced, inflate_only, allow_missing, same_layout
      real(c_double), value      :: inf_lower, inf_upper, sd_lower, sd_max_change
   end subroutine begin_interface
   subroutine update_interface(lon, lat, vloc, which_vert, cutoff, maxdist, vert_norm, obs_prior, obs_inc, &
                               prior_mean, prior_var, orig_mean, orig_var, obs, obs_var) bind(C)
      import :: c_int, c_double
      real(c_double), value      :: lon, lat, vloc, cutoff, maxdist, vert_norm, prior_mean, prior_var
      real(c_double), value      :: orig_mean, orig_var
      real(c_double), value      :: obs, obs_var
      integer(c_int), value      :: which_vert
      real(c_double), intent(in) :: obs_prior(*), obs_inc(*)
   end subroutine update_interface
   subroutine finish_interface(copies, inf_mean, inf_sd, updated, ok) bind(C)
      import :: c_int, c_double
      real(c_double), intent(inout) :: copies(*), inf_mean(*), inf_sd(*)
      integer(c_int), intent(out)   :: updated(*), ok(*)
   end subroutine finish_interface
end interface

abstract interface
   subroutine obs_begin_interface(n, copies, lon, lat, vloc, which_vert, ok, obs_index) bind(C)
      import :: c_int, c_int64_t, c_double
      integer(c_int64_t), value      :: n
      real(c_double),     intent(in) :: copies(*), lon(*), lat(*), vloc(*)
      integer(c_int),     intent(in) :: which_vert(*), ok(*)
      integer(c_int64_t), intent(in) :: obs_index(*)
   end subroutine obs_begin_interface
   subroutine schedule_interface(num_obs, lon, lat, maxdist, good, order, batch_end, num_batches) bind(C)
      import :: c_int, c_int64_t, c_double
      integer(c_int64_t), value       :: num_obs
      real(c_double),     intent(in)  :: lon(*), lat(*), maxdist(*)
      integer(c_int),     intent(in)  :: good(*)
      integer(c_int64_t), intent(out) :: order(*), batch_end(*), num_batches
   end subroutine schedule_interface
   subroutine get_obs_interface(count, local_index, copies) bind(C)
      import :: c_int, c_int64_t, c_double
      integer(c_int),     value       :: count
      integer(c_int64_t), intent(in)  :: local_index(*)
      real(c_double),     intent(out) :: copies(*)
   end subroutine get_obs_interface
   subroutine update_batch_interface(count, record_length, records) bind(C)
      import :: c_int, c_double
      integer(c_int), value      :: count, record_length
      real(c_double), intent(in) :: records(*)
   end subroutine update_batch_interface
   subroutine envar_interface(n, copies, obs_value, err_var, lon, lat, vloc, which_vert, ok, obs_index, dist, &
                              lower, upper, cutoff, vert_norm) bind(C)
      import :: c_int, c_int64_t, c_double
      integer(c_int64_t), value      :: n
      real(c_double),     intent(in) :: copies(*), obs_value(*), err_var(*), lon(*), lat(*), vloc(*)
      integer(c_int),     intent(in) :: which_vert(*), ok(*), dist(*)
      integer(c_int64_t), intent(in) :: obs_index(*)
      real(c_double),     intent(in) :: lower(*), upper(*)
      real(c_double),     value      :: cutoff, vert_norm
   end subroutine envar_interface
   subroutine fo_window_interface(n, records, posterior, my_num_vars, num_copies, copies, inflate_copy) bind(C)
      import :: c_int, c_int64_t, c_double
      integer(c_int),     value      :: n, posterior, num_copies, inflate_copy
      integer(c_int64_t), value      :: my_num_vars
      real(c_double),     intent(in) :: records(*), copies(*)
   end subroutine fo_window_interface
   subroutine push_interface(ens_size, my_num_vars, num_copies, copies) bind(C)
      import :: c_int, c_int64_t, c_double
      integer(c_int),     value      :: ens_size, num_copies
      integer(c_int64_t), value      :: my_num_vars
      real(c_double),     intent(in) :: copies(*)
   end subroutine push_interface
   subroutine input_interface(ens_size, my_num_vars, num_copies, copies) bind(C)
      import :: c_int, c_int64_t, c_double
      integer(c_int),     value         :: ens_size, num_copies
      integer(c_int64_t), value         :: my_num_vars
      real(c_double),     intent(inout) :: copies(*)
   end subroutine input_interface
   subroutine fo_get_interface(key, ens_size, copies, values, status) bind(C)
      import :: c_int, c_double
      integer(c_int), value       :: key, ens_size
      integer(c_int), intent(in)  :: copies(*)
      real(c_double), intent(out) :: values(*)
      integer(c_int), intent(out) :: status(*)
   end subroutine fo_get_interface
   subroutine fo_compare_interface(obs_type, ens_size, own, own_status, members, member_status) bind(C)
      import :: c_int, c_double
      integer(c_int), value      :: obs_type, ens_size
      real(c_double), intent(in) :: own(*), members(*)
      integer(c_int), intent(in) :: own_status(*), member_status(*)
   end subroutine fo_compare_interface
   subroutine fo_done_interface() bind(C)
   end subroutine fo_done_interface
   subroutine obs_all_interface(n, record_length, records) bind(C)
      import :: c_int, c_int64_t, c_double
      integer(c_int64_t), value      :: n
      integer(c_int),     value      :: record_length
      real(c_double),     intent(in) :: records(*)
   end subroutine obs_all_interface
   subroutine run_batches_interface() bind(C)
   end subroutine run_batches_interface
   subroutine inflate_interface(ens_size, my_num_vars, num_copies, copies, inflate_copy, kind, num_qty, qty_dist, &
                                qty_lower, qty_upper, allow_missing) bind(C)
      import :: c_int, c_int64_t, c_double
      integer(c_int),     value         :: ens_size, num_copies, inflate_copy, num_qty, allow_missing
      integer(c_int64_t), value         :: my_num_vars
      real(c_double),     intent(inout) :: copies(*)
      integer(c_int),     intent(in)    :: kind(*), qty_dist(*)
      real(c_double),     intent(in)    :: qty_lower(*), qty_upper(*)
   end subroutine inflate_interface
   subroutine advance_interface(ens_size, my_num_vars, num_copies, copies, target_days, target_seconds) bind(C)
      import :: c_int, c_int64_t, c_double
      integer(c_int),     value         :: ens_size, num_copies, target_days, target_seconds
      integer(c_int64_t), value         :: my_num_vars
      real(c_double),     intent(inout) :: copies(*)
   end subroutine advance_interface
   subroutine fgat_window_interface(n, records) bind(C)
      import :: c_int, c_double
      integer(c_int), value      :: n
      real(c_double), intent(in) :: records(*)
   end subroutine fgat_window_interface
end interface

!> A batch record (update_batch): the observation's global index, whether it is assimilated (its probit
!> transforms succeeded), location (radians, vertical, which_vert), localization half-width, prior mean and
!> variance (probit space), original prior mean and variance, value and error variance, vertical normalization (as
!> update's), then its prior and increments (probit space).
integer, parameter, public :: BATCH_RECORD_HEAD = 14
!> An obs_all record: the global index; DART QC 0; the setup probit transform succeeded; the prior may be updated
!> (obs_begin's ok); location (radians, vertical, which_vert); localization half-width; vertical normalization;
!> original prior mean and variance; value; error variance; filter (1 EAKF, 2 bounded normal RHF, 0 other) and its
!> bounds (flags 2 below + 4 above, lower, upper); extended-state distribution (1 bounded normal rank histogram,
!> 0 normal, plus the bound flags) and its bounds; 3 spare; then the prior in probit space and in physical space.
integer, parameter, public :: OBS_ALL_HEAD = 24

procedure(begin_interface),  pointer :: hook_begin  => null()
procedure(update_interface), pointer :: hook_update => null()
procedure(finish_interface), pointer :: hook_finish => null()
procedure(obs_begin_interface),    pointer :: hook_obs_begin    => null()
procedure(schedule_interface),     pointer :: hook_schedule     => null()
procedure(get_obs_interface),      pointer :: hook_get_obs      => null()
procedure(update_batch_interface), pointer :: hook_update_batch => null()
procedure(envar_interface),        pointer :: hook_envar        => null()
procedure(fo_window_interface),    pointer :: hook_fo_window    => null()
procedure(fo_get_interface),       pointer :: hook_fo_get       => null()
procedure(fo_compare_interface),   pointer :: hook_fo_compare   => null()
procedure(fo_done_interface),      pointer :: hook_fo_done      => null()
integer :: fo_mode = 0
logical :: fo_posterior = .false.
integer :: fo_inflate_copy = 0
procedure(push_interface),         pointer :: hook_push         => null()
procedure(input_interface),        pointer :: hook_input        => null()
procedure(obs_all_interface),      pointer :: hook_obs_all      => null()
procedure(run_batches_interface),  pointer :: hook_run_batches  => null()
integer :: device_mode = 0
procedure(advance_interface),      pointer :: hook_advance      => null()
procedure(fgat_window_interface),  pointer :: hook_fgat_window  => null()
procedure(inflate_interface),      pointer :: hook_inflate      => null()

contains

!> Register the backend (C function pointers; null pointers unregister it).
subroutine dart_set_state_update_hook(begin, update, finish) bind(C, name='dart_set_state_update_hook')
type(c_funptr), value :: begin, update, finish
if (c_associated(begin) .and. c_associated(update) .and. c_associated(finish)) then
   call c_f_procpointer(begin,  hook_begin)
   call c_f_procpointer(update, hook_update)
   call c_f_procpointer(finish, hook_finish)
else
   hook_begin  => null()
   hook_update => null()
   hook_finish => null()
endif
end subroutine dart_set_state_update_hook

logical function state_update_hook_active()
state_update_hook_active = associated(hook_update)
end function state_update_hook_active

!> Register the backend's batch functions (null pointers unregister them).
subroutine dart_set_batch_hook(obs_begin, schedule, get_obs, update_batch) bind(C, name='dart_set_batch_hook')
type(c_funptr), value :: obs_begin, schedule, get_obs, update_batch
if (c_associated(obs_begin) .and. c_associated(schedule) .and. c_associated(get_obs) .and. &
    c_associated(update_batch)) then
   call c_f_procpointer(obs_begin,    hook_obs_begin)
   call c_f_procpointer(schedule,     hook_schedule)
   call c_f_procpointer(get_obs,      hook_get_obs)
   call c_f_procpointer(update_batch, hook_update_batch)
else
   hook_obs_begin    => null()
   hook_schedule     => null()
   hook_get_obs      => null()
   hook_update_batch => null()
endif
end subroutine dart_set_batch_hook

logical function batch_hook_active()
batch_hook_active = associated(hook_update_batch)
end function batch_hook_active

!> Register the batch loop on the device (G6.1): mode 1 runs it there, 2 checks the host loop's increments; null
!> pointers or mode 0 unregister it.
subroutine dart_set_batch_device_hook(obs_all, run_batches, mode) bind(C, name='dart_set_batch_device_hook')
type(c_funptr), value :: obs_all, run_batches
integer(c_int), value :: mode
if (c_associated(obs_all) .and. c_associated(run_batches) .and. mode > 0) then
   call c_f_procpointer(obs_all,     hook_obs_all)
   call c_f_procpointer(run_batches, hook_run_batches)
   device_mode = mode
else
   hook_obs_all     => null()
   hook_run_batches => null()
   device_mode = 0
endif
end subroutine dart_set_batch_device_hook

!> 0 the host's batch loop, 1 the device's, 2 the host's checked by the device.
integer function batch_device_mode()
batch_device_mode = device_mode
end function batch_device_mode

!> Register the advance without transposes (G6.2; a null pointer unregisters it).
subroutine dart_set_advance_hook(advance) bind(C, name='dart_set_advance_hook')
type(c_funptr), value :: advance
if (c_associated(advance)) then
   call c_f_procpointer(advance, hook_advance)
else
   hook_advance => null()
endif
end subroutine dart_set_advance_hook

logical function advance_hook_active()
advance_hook_active = associated(hook_advance)
end function advance_hook_active

!> Register the prior inflation on the backend (G6.3a; a null pointer unregisters it).
subroutine dart_set_inflate_hook(inflate) bind(C, name='dart_set_inflate_hook')
type(c_funptr), value :: inflate
if (c_associated(inflate)) then
   call c_f_procpointer(inflate, hook_inflate)
else
   hook_inflate => null()
endif
end subroutine dart_set_inflate_hook

logical function inflate_hook_active()
inflate_hook_active = associated(hook_inflate)
end function inflate_hook_active

!> Register the backend's ensemble-variational centre (a null pointer unregisters it).
subroutine dart_set_envar_hook(envar) bind(C, name='dart_set_envar_hook')
type(c_funptr), value :: envar
if (c_associated(envar)) then
   call c_f_procpointer(envar, hook_envar)
else
   hook_envar => null()
endif
end subroutine dart_set_envar_hook

logical function envar_hook_active()
envar_hook_active = associated(hook_envar)
end function envar_hook_active

!> Register the members' forward operators (null pointers or mode 0 unregister them); posterior 1: the posterior
!> operators too (G6.3b, with the push hook).
subroutine dart_set_fo_hook(window, get, compare, done, mode, posterior) bind(C, name='dart_set_fo_hook')
type(c_funptr), value :: window, get, compare, done
integer(c_int), value :: mode, posterior
if (c_associated(window) .and. c_associated(get) .and. c_associated(compare) .and. c_associated(done) .and. &
    mode > 0) then
   call c_f_procpointer(window,  hook_fo_window)
   call c_f_procpointer(get,     hook_fo_get)
   call c_f_procpointer(compare, hook_fo_compare)
   call c_f_procpointer(done,    hook_fo_done)
   fo_mode = mode
   fo_posterior = posterior /= 0
else
   hook_fo_window  => null()
   hook_fo_get     => null()
   hook_fo_compare => null()
   hook_fo_done    => null()
   fo_mode = 0
   fo_posterior = .false.
endif
end subroutine dart_set_fo_hook

!> Whether the members' operators serve the posterior operators too.
logical function fo_hook_posterior()
fo_hook_posterior = fo_mode > 0 .and. fo_posterior
end function fo_hook_posterior

!> Register the analyses' push to the members (G6.3b; a null pointer unregisters it).
subroutine dart_set_push_hook(push) bind(C, name='dart_set_push_hook')
type(c_funptr), value :: push
if (c_associated(push)) then
   call c_f_procpointer(push, hook_push)
else
   hook_push => null()
endif
end subroutine dart_set_push_hook

logical function push_hook_active()
push_hook_active = associated(hook_push)
end function push_hook_active

!> Register the initial ensemble's members from the members themselves instead of the input file (a null pointer
!> unregisters it).
subroutine dart_set_input_hook(input) bind(C, name='dart_set_input_hook')
type(c_funptr), value :: input
if (c_associated(input)) then
   call c_f_procpointer(input, hook_input)
else
   hook_input => null()
endif
end subroutine dart_set_input_hook

logical function input_hook_active()
input_hook_active = associated(hook_input)
end function input_hook_active

!> Register the members' operators at the observations' own times (§4.3.2 P3; a null pointer unregisters them):
!> windows that end at the analysis time, and the next window's records before each advance.
subroutine dart_set_fgat_hook(window) bind(C, name='dart_set_fgat_hook')
type(c_funptr), value :: window
if (c_associated(window)) then
   call c_f_procpointer(window, hook_fgat_window)
else
   hook_fgat_window => null()
endif
end subroutine dart_set_fgat_hook

logical function fgat_hook_active()
fgat_hook_active = associated(hook_fgat_window)
end function fgat_hook_active

!> The prior inflation's copy for the members' values (§4.3.2 P2; filter, before the prior operators; 0: none).
subroutine set_fo_inflation(copy)
integer, intent(in) :: copy
fo_inflate_copy = copy
end subroutine set_fo_inflation

integer function fo_inflation_copy()
fo_inflation_copy = fo_inflate_copy
end function fo_inflation_copy

!> 0 without the members' forward operators, 1 with them, 2 comparing them with DART's own.
integer function fo_hook_mode()
fo_hook_mode = fo_mode
end function fo_hook_mode

end module state_update_hook_mod
