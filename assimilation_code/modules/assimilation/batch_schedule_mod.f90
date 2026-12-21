! DART software - Copyright UCAR. This open source software is provided
! by UCAR, "as is", without charge, subject to all terms of use at
! http://www.image.ucar.edu/DAReS/DART/DART_download

!> Groups observations into batches that can be assimilated together and
!> still give exactly the result of DART's serial (one observation at a time)
!> assimilation.
!>
!> Each observation i has a reach r_i: the distance beyond which its
!> localization weight is zero (2 * cutoff for Gaspari-Cohn).  Two observations
!> 'touch' if their reach discs overlap, d(i,j) < r_i + r_j.  Only observations
!> that touch can interact: update the same state element, or one update the
!> prior of the other.  Each observation is placed in the batch after the
!> latest batch of any EARLIER observation (in DART's order) that it touches:
!>
!>    batch(i) = 1 + max{ batch(j) : j < i, d(i,j) < r_i + r_j }
!>
!> so no two observations in one batch touch, and every touching pair keeps
!> DART's order.
!>
!> Distances are horizontal only (see get_horizontal_location in the location
!> module), which are never larger than the distance used for localization.
!> Touching pairs are found with the location module's own get_close routines,
!> not the model_mod versions, to avoid computing all N^2/2 distances.
!>
!> Assumes an observation only updates items (state elements, other
!> observations' priors) within its reach horizontally.  A model_mod
!> get_close_obs/get_close_state may change distances or drop items, but must
!> not add items from further away (pywatershed and wrf_hydro streamflow
!> observations do; see assim_tools_mod.rst).  threed_sphere also needs
!> location_nml:approximate_distance = .false.

module batch_schedule_mod

use types_mod,     only : r8
use utilities_mod, only : error_handler, E_ERR, E_MSG
use location_mod,  only : location_type, get_close_type, get_close_init, &
                          get_close_destroy, get_horizontal_location,    &
                          loc_get_close_obs => get_close_obs

implicit none
private

public :: batch_schedule_type, build_batch_schedule, destroy_batch_schedule, &
          serial_batch_schedule, batches_touch, BATCH_TOUCH_TOLERANCE

!> Observations in batch b are batch_obs(batch_start(b) : batch_start(b+1)-1),
!> in ascending (DART) order.  batch_of(i) is the batch of observation i.
type batch_schedule_type
   integer              :: num_obs     = 0
   integer              :: num_batches = 0
   integer              :: max_batch_size = 0
   integer, allocatable :: batch_of(:)     ! (num_obs)
   integer, allocatable :: batch_start(:)  ! (num_batches+1)
   integer, allocatable :: batch_obs(:)    ! (num_obs)
end type batch_schedule_type

!> Relative tolerance added to r_i + r_j when testing for touching, so that
!> rounding in the computed distances can only add touches, never miss one.
real(r8), parameter :: BATCH_TOUCH_TOLERANCE = 1.0e-6_r8

character(len=*), parameter :: source = 'batch_schedule_mod.f90'
character(len=512) :: msgstring

contains

!-----------------------------------------------------------------------------

!> True if two observations at horizontal distance dist, with reaches
!> reach_i and reach_j, are treated as touching.

pure function batches_touch(dist, reach_i, reach_j)

real(r8), intent(in) :: dist, reach_i, reach_j
logical              :: batches_touch

batches_touch = dist < (reach_i + reach_j) * (1.0_r8 + BATCH_TOUCH_TOLERANCE)

end function batches_touch

!-----------------------------------------------------------------------------

!> Build the batch schedule for num_obs observations at locations locs(:),
!> given in DART's order, with reaches reach(:).

subroutine build_batch_schedule(sched, num_obs, locs, reach)

type(batch_schedule_type), intent(inout) :: sched
integer,                   intent(in)    :: num_obs
type(location_type),       intent(in)    :: locs(:)
real(r8),                  intent(in)    :: reach(:)

type(location_type), allocatable :: hlocs(:)
type(get_close_type) :: gc
integer,  allocatable :: close_ind(:), dummy_qty(:), dummy_type(:)
real(r8), allocatable :: close_dist(:)
real(r8) :: maxdist
integer  :: i, j, k, b, num_close

call destroy_batch_schedule(sched)

if (size(locs) < num_obs .or. size(reach) < num_obs) then
   write(msgstring, '(A,3I10)') 'locs and reach must have at least num_obs items: ', &
                                num_obs, size(locs), size(reach)
   call error_handler(E_ERR, 'build_batch_schedule', msgstring, source)
endif

sched%num_obs = num_obs
allocate(sched%batch_of(num_obs), sched%batch_obs(num_obs))

if (num_obs == 0) then
   allocate(sched%batch_start(1))
   sched%batch_start(1) = 1
   return
endif

if (any(reach(1:num_obs) < 0.0_r8)) then
   call error_handler(E_ERR, 'build_batch_schedule', 'reach must not be negative', source)
endif

allocate(hlocs(num_obs), close_ind(num_obs), close_dist(num_obs), &
         dummy_qty(num_obs), dummy_type(num_obs))

do i = 1, num_obs
   hlocs(i) = get_horizontal_location(locs(i))
enddo
dummy_qty(:)  = 0
dummy_type(:) = 0

! Any touching pair is within 2*max(reach) (plus the tolerance).
maxdist = 2.0_r8 * maxval(reach(1:num_obs)) * (1.0_r8 + 2.0_r8*BATCH_TOUCH_TOLERANCE)
call get_close_init(gc, num_obs, maxdist, hlocs)

do i = 1, num_obs
   ! base_type -1: a single maxdist for all observations (see get_close_init).
   call loc_get_close_obs(gc, hlocs(i), -1, hlocs, dummy_qty, dummy_type, &
                          num_close, close_ind, close_dist)
   b = 0
   do k = 1, num_close
      j = close_ind(k)
      if (j >= i) cycle
      if (batches_touch(close_dist(k), reach(i), reach(j))) b = max(b, sched%batch_of(j))
   enddo
   sched%batch_of(i) = b + 1
enddo

call get_close_destroy(gc)

call fill_batch_lists(sched)

deallocate(hlocs, close_ind, close_dist, dummy_qty, dummy_type)

end subroutine build_batch_schedule

!-----------------------------------------------------------------------------

!> The schedule of DART's serial loop: observation i alone in batch i.

subroutine serial_batch_schedule(sched, num_obs)

type(batch_schedule_type), intent(inout) :: sched
integer,                   intent(in)    :: num_obs

integer :: i

call destroy_batch_schedule(sched)

sched%num_obs = num_obs
allocate(sched%batch_of(num_obs), sched%batch_obs(num_obs))
do i = 1, num_obs
   sched%batch_of(i) = i
enddo

call fill_batch_lists(sched)

end subroutine serial_batch_schedule

!-----------------------------------------------------------------------------

!> From batch_of(:), build batch_start(:) and batch_obs(:) with a stable
!> counting sort, so each batch lists its observations in ascending order.

subroutine fill_batch_lists(sched)

type(batch_schedule_type), intent(inout) :: sched

integer, allocatable :: next(:)
integer :: i, b, nb

nb = 0
if (sched%num_obs > 0) nb = maxval(sched%batch_of)
sched%num_batches = nb

allocate(sched%batch_start(nb+1), next(nb+1))

sched%batch_start(:) = 0
do i = 1, sched%num_obs
   b = sched%batch_of(i)
   sched%batch_start(b+1) = sched%batch_start(b+1) + 1
enddo

sched%max_batch_size = 0
if (nb > 0) sched%max_batch_size = maxval(sched%batch_start(2:nb+1))

sched%batch_start(1) = 1
do b = 1, nb
   sched%batch_start(b+1) = sched%batch_start(b) + sched%batch_start(b+1)
enddo

next(:) = sched%batch_start(:)
do i = 1, sched%num_obs
   b = sched%batch_of(i)
   sched%batch_obs(next(b)) = i
   next(b) = next(b) + 1
enddo

deallocate(next)

end subroutine fill_batch_lists

!-----------------------------------------------------------------------------

subroutine destroy_batch_schedule(sched)

type(batch_schedule_type), intent(inout) :: sched

if (allocated(sched%batch_of))    deallocate(sched%batch_of)
if (allocated(sched%batch_start)) deallocate(sched%batch_start)
if (allocated(sched%batch_obs))   deallocate(sched%batch_obs)
sched%num_obs        = 0
sched%num_batches    = 0
sched%max_batch_size = 0

end subroutine destroy_batch_schedule

!-----------------------------------------------------------------------------

end module batch_schedule_mod
