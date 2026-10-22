! DART software - Copyright UCAR. This open source software is provided
! by UCAR, "as is", without charge, subject to all terms of use at
! http://www.image.ucar.edu/DAReS/DART/DART_download

!> ailes: an external backend for filter_assim's state update, the loop that, for each observation, finds this
!> task's state elements within the localization distance and regresses them (and updates their spatially varying
!> state-space inflation). A program that links DART as a library (ailes's les_da, which runs it on GPUs) registers
!> three C functions with dart_set_state_update_hook before calling filter; without them DART uses its own loop.
!>
!>   begin   once per filter_assim, after the state's probit transforms: this task's state elements (their
!>           probit-space ensembles, inflation mean, sd and base, locations, whether each may be updated) and the
!>           settings the update uses;
!>   update  per assimilated observation, instead of get_close_state and the state update loop: its location,
!>           localization half-width and largest distance, and its prior and increments in probit space;
!>   finish  once, before the inverse transforms: the updated ensembles and inflation, and which elements any
!>           observation updated.
!>
!> The backend reproduces the loop for one group, the threed_sphere distance (exact trigonometry, the default
!> vertical normalizations) and Gaspari-Cohn localization, without obs-impact tables or sampling-error correction;
!> state_update_hook_check stops with an error for any other setting.

module state_update_hook_mod

use iso_c_binding, only : c_int, c_int64_t, c_double, c_funptr, c_f_procpointer, c_associated

implicit none
private

public :: dart_set_state_update_hook, state_update_hook_active, hook_begin, hook_update, hook_finish

abstract interface
   subroutine begin_interface(ens_size, n, copies, inf_mean, inf_sd, ss_base, lon, lat, vloc, which_vert, ok, &
                              vert_norm, horiz_only, varying_inflate, enhanced, inf_lower, inf_upper, sd_lower, &
                              sd_max_change, inflate_only) bind(C)
      import :: c_int, c_int64_t, c_double
      integer(c_int),     value :: ens_size
      integer(c_int64_t), value :: n
      real(c_double), intent(in) :: copies(*), inf_mean(*), inf_sd(*), ss_base(*), lon(*), lat(*), vloc(*)
      integer(c_int), intent(in) :: which_vert(*), ok(*)
      real(c_double), intent(in) :: vert_norm(4)
      integer(c_int), value      :: horiz_only, varying_inflate, enhanced, inflate_only
      real(c_double), value      :: inf_lower, inf_upper, sd_lower, sd_max_change
   end subroutine begin_interface
   subroutine update_interface(lon, lat, vloc, which_vert, cutoff, maxdist, obs_prior, obs_inc, prior_mean, &
                               prior_var, orig_mean, orig_var, obs, obs_var) bind(C)
      import :: c_int, c_double
      real(c_double), value      :: lon, lat, vloc, cutoff, maxdist, prior_mean, prior_var, orig_mean, orig_var
      real(c_double), value      :: obs, obs_var
      integer(c_int), value      :: which_vert
      real(c_double), intent(in) :: obs_prior(*), obs_inc(*)
   end subroutine update_interface
   subroutine finish_interface(copies, inf_mean, inf_sd, updated) bind(C)
      import :: c_int, c_double
      real(c_double), intent(inout) :: copies(*), inf_mean(*), inf_sd(*)
      integer(c_int), intent(out)   :: updated(*)
   end subroutine finish_interface
end interface

procedure(begin_interface),  pointer :: hook_begin  => null()
procedure(update_interface), pointer :: hook_update => null()
procedure(finish_interface), pointer :: hook_finish => null()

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

end module state_update_hook_mod
