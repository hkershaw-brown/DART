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
!> An ensemble-variational centre (DATA_ASSIMILATION_PLAN.md §5.3.1; with batches, and dart_set_envar_hook):
!>
!>   envar         after obs_begin, every task: this task's observations in physical space (their prior
!>                 ensembles before the probit transforms, values, error variances, locations, whether each is
!>                 assimilated as obs_begin's ok, global indices, their probit distributions as qty_dist's with
!>                 bounds: QCEFF's extended state), the default localization half-width (radians)
!>                 and the height vertical normalization (get_dist's metres per radian; 0 without vertical
!>                 localization). The backend computes its centre from the state's and the observations' priors;
!>                 at finish it may recentre the analyses on it.

module state_update_hook_mod

use iso_c_binding, only : c_int, c_int64_t, c_double, c_funptr, c_f_procpointer, c_associated

implicit none
private

public :: dart_set_state_update_hook, state_update_hook_active, hook_begin, hook_update, hook_finish, &
          dart_set_batch_hook, batch_hook_active, hook_obs_begin, hook_schedule, hook_get_obs, hook_update_batch, &
          dart_set_envar_hook, envar_hook_active, hook_envar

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
end interface

!> A batch record (update_batch): the observation's global index, whether it is assimilated (its probit
!> transforms succeeded), location (radians, vertical, which_vert), localization half-width, prior mean and
!> variance (probit space), original prior mean and variance, value and error variance, vertical normalization (as
!> update's), then its prior and increments (probit space).
integer, parameter, public :: BATCH_RECORD_HEAD = 14

procedure(begin_interface),  pointer :: hook_begin  => null()
procedure(update_interface), pointer :: hook_update => null()
procedure(finish_interface), pointer :: hook_finish => null()
procedure(obs_begin_interface),    pointer :: hook_obs_begin    => null()
procedure(schedule_interface),     pointer :: hook_schedule     => null()
procedure(get_obs_interface),      pointer :: hook_get_obs      => null()
procedure(update_batch_interface), pointer :: hook_update_batch => null()
procedure(envar_interface),        pointer :: hook_envar        => null()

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

end module state_update_hook_mod
