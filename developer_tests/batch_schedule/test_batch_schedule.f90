! DART software - Copyright UCAR. This open source software is provided
! by UCAR, "as is", without charge, subject to all terms of use at
! http://www.image.ucar.edu/DAReS/DART/DART_download

!> Tests batch_schedule_mod against a brute-force O(N^2) check.
!>
!> For every schedule:
!>   - every touching pair i < j is in DART's order: batch(i) < batch(j)
!>   - no two observations in one batch touch
!>   - the schedule equals the brute-force one: batch(i) is exactly
!>     1 + the latest batch of any earlier observation it touches
!>     (so get_close did not miss or invent a neighbour)
!>   - batch_start / batch_obs list every observation once, in ascending order
!>
!> Built for both the oned and threed_sphere location modules; see the
!> work_oned and work_threed_sphere directories.

program test_batch_schedule

use types_mod,          only : r8, PI
use utilities_mod,      only : initialize_utilities, finalize_utilities
use random_seq_mod,     only : random_seq_type, init_random_seq, random_uniform
use location_mod,       only : location_type, set_location, get_dist, &
                               get_horizontal_location, LocationDims, LocationName
use batch_schedule_mod, only : batch_schedule_type, build_batch_schedule, &
                               destroy_batch_schedule, serial_batch_schedule, &
                               batches_touch
use test                ! fortran-testanything

implicit none

type(random_seq_type)     :: rs
type(batch_schedule_type) :: sched
type(location_type), allocatable :: locs(:)
real(r8),            allocatable :: reach(:)
real(r8) :: reach_classes(3)
integer  :: n, iset, i
character(len=128) :: label

call initialize_utilities('test_batch_schedule')
call init_random_seq(rs, 13)

call plan(6*5 + 7 + 4 + 3)

write(*,'(A,A)') '# location module: ', trim(LocationName)

! Reach classes in the units of the location module: oned is a [0,1) domain,
! threed_sphere distances are radians.
if (LocationDims == 1) then
   reach_classes = (/ 0.005_r8, 0.01_r8, 0.03_r8 /)
else
   reach_classes = (/ 0.02_r8, 0.05_r8, 0.10_r8 /)
endif

!----------------------------------------------------------------------
! Random observation sets: single reach and mixed reaches (as with
! special_localization_cutoffs).  6 sets x 5 checks.
!----------------------------------------------------------------------
do iset = 1, 6
   n = 500 * iset
   allocate(locs(n), reach(n))
   do i = 1, n
      locs(i) = random_location(rs)
      if (mod(iset, 2) == 1) then
         reach(i) = reach_classes(2)
      else
         reach(i) = reach_classes(1 + int(3.0_r8 * random_uniform(rs)))
      endif
   enddo
   call build_batch_schedule(sched, n, locs, reach)
   write(label, '(A,I2,A,I6,A,I6,A)') 'random set ', iset, ' (', n, ' obs, ', &
                                      sched%num_batches, ' batches)'
   call check_schedule(sched, n, locs, reach, trim(label))
   deallocate(locs, reach)
enddo

!----------------------------------------------------------------------
! The chain from the explainer: i and j don't touch, k touches both.
! In DART's order i, k, j they go in batches 1, 2, 3.  A fourth observation
! far away goes in batch 1.  (7 checks)
!----------------------------------------------------------------------
n = 4
allocate(locs(n), reach(n))
reach(:) = reach_classes(1)
locs(1) = location_at(0.10_r8)                      ! i
locs(2) = location_at(0.10_r8 + 1.5_r8*reach(1))    ! k: touches i and j
locs(3) = location_at(0.10_r8 + 3.0_r8*reach(1))    ! j: 3 reaches from i, no touch
locs(4) = location_at(0.60_r8)                      ! far away
call build_batch_schedule(sched, n, locs, reach)
call ok(sched%batch_of(1) == 1, 'chain: i in batch 1')
call ok(sched%batch_of(2) == 2, 'chain: k in batch 2')
call ok(sched%batch_of(3) == 3, 'chain: j in batch 3')
call ok(sched%batch_of(4) == 1, 'chain: distant observation in batch 1')
call ok(sched%num_batches == 3, 'chain: 3 batches')
call ok(.not. batches_touch(horiz_dist(locs(1), locs(3)), reach(1), reach(3)), &
        'chain: i and j do not touch')
call ok(sched%batch_obs(sched%batch_start(1)) == 1 .and. &
        sched%batch_obs(sched%batch_start(1)+1) == 4, 'chain: batch 1 lists i then the distant obs')
deallocate(locs, reach)

!----------------------------------------------------------------------
! Geometry edge cases (4 checks)
!----------------------------------------------------------------------
n = 2
allocate(locs(n), reach(n))
reach(:) = reach_classes(1)
if (LocationDims == 1) then
   ! periodic domain: 0.001 and 0.999 are 0.002 apart
   locs(1) = set_location((/ 0.001_r8 /))
   locs(2) = set_location((/ 0.999_r8 /))
   call build_batch_schedule(sched, n, locs, reach)
   call ok(sched%batch_of(2) == 2, 'wrap: observations either side of 0/1 touch')
   locs(2) = set_location((/ 0.5_r8 /))
   call build_batch_schedule(sched, n, locs, reach)
   call ok(sched%batch_of(2) == 1, 'wrap: observations half a domain apart do not touch')
   locs(1) = set_location((/ 0.25_r8 /)); locs(2) = set_location((/ 0.25_r8 /))
   call build_batch_schedule(sched, n, locs, reach)
   call ok(sched%batch_of(2) == 2, 'same location touches')
   ! unequal reaches: 0.03 apart, reaches 0.03 and 0.005 -> touch
   reach(1) = reach_classes(3); reach(2) = reach_classes(1)
   locs(1) = set_location((/ 0.20_r8 /)); locs(2) = set_location((/ 0.23_r8 /))
   call build_batch_schedule(sched, n, locs, reach)
   call ok(sched%batch_of(2) == 2, 'unequal reaches: touch when d < r_i + r_j')
else
   ! dateline: lon 0.05 and 359.95 degrees are 0.1 degrees apart
   locs(1) = set_location((/   0.05_r8, 10.0_r8, 50000.0_r8, 2.0_r8 /))
   locs(2) = set_location((/ 359.95_r8, 10.0_r8, 50000.0_r8, 2.0_r8 /))
   call build_batch_schedule(sched, n, locs, reach)
   call ok(sched%batch_of(2) == 2, 'dateline: observations either side of lon 0 touch')
   ! pole: lat 89.95 at lon 0 and lon 180 are 0.1 degrees apart
   locs(1) = set_location((/   0.0_r8, 89.95_r8, 1000.0_r8, 3.0_r8 /))
   locs(2) = set_location((/ 180.0_r8, 89.95_r8, 1000.0_r8, 3.0_r8 /))
   call build_batch_schedule(sched, n, locs, reach)
   call ok(sched%batch_of(2) == 2, 'pole: observations across the pole touch')
   ! same horizontal location, far apart vertically and in different vertical
   ! coordinates: horizontal-only scheduling must treat them as touching
   locs(1) = set_location((/ 100.0_r8, -30.0_r8, 100000.0_r8, 2.0_r8 /))  ! pressure
   locs(2) = set_location((/ 100.0_r8, -30.0_r8,  20000.0_r8, 3.0_r8 /))  ! height
   call build_batch_schedule(sched, n, locs, reach)
   call ok(sched%batch_of(2) == 2, 'vertical: same lon/lat, different vertical coordinates touch')
   locs(2) = set_location((/ 100.0_r8, -30.0_r8, 1.0_r8, -1.0_r8 /))    ! surface
   call build_batch_schedule(sched, n, locs, reach)
   call ok(sched%batch_of(2) == 2, 'vertical: surface and upper-air at same lon/lat touch')
endif
deallocate(locs, reach)

!----------------------------------------------------------------------
! Degenerate cases (3 checks)
!----------------------------------------------------------------------
allocate(locs(1), reach(1))
locs(1) = location_at(0.3_r8)
reach(1) = reach_classes(1)
call build_batch_schedule(sched, 0, locs, reach)
call ok(sched%num_batches == 0 .and. sched%batch_start(1) == 1, 'zero observations: no batches')
call build_batch_schedule(sched, 1, locs, reach)
call ok(sched%num_batches == 1 .and. sched%batch_of(1) == 1, 'one observation: one batch')
deallocate(locs, reach)

call serial_batch_schedule(sched, 5)
call ok(sched%num_batches == 5 .and. all(sched%batch_obs == (/1,2,3,4,5/)) .and. &
        all(sched%batch_start == (/1,2,3,4,5,6/)), 'serial schedule: one observation per batch')

call destroy_batch_schedule(sched)
call done_testing()
call finalize_utilities()

contains

!----------------------------------------------------------------------

function horiz_dist(a, b)
type(location_type), intent(in) :: a, b
real(r8) :: horiz_dist
horiz_dist = get_dist(get_horizontal_location(a), get_horizontal_location(b))
end function horiz_dist

!----------------------------------------------------------------------
!> A location at distance f along a line from the origin: oned x = f;
!> threed_sphere f radians east along the equator.

function location_at(f)
real(r8), intent(in) :: f
type(location_type)  :: location_at
if (LocationDims == 1) then
   location_at = set_location((/ f /))
else
   location_at = set_location((/ f * 180.0_r8 / PI, 0.0_r8, 50000.0_r8, 2.0_r8 /))
endif
end function location_at

!----------------------------------------------------------------------
!> Random location.  threed_sphere: a regional patch (so batches are
!> non-trivial) that crosses the dateline, plus a polar cap; random vertical
!> coordinate type and value.

function random_location(r)
type(random_seq_type), intent(inout) :: r
type(location_type) :: random_location
real(r8) :: lon, lat, u
integer  :: wv

if (LocationDims == 1) then
   random_location = set_location((/ random_uniform(r) /))
   return
endif

u = random_uniform(r)
if (u < 0.8_r8) then
   lon = modulo(350.0_r8 + 40.0_r8 * random_uniform(r), 360.0_r8)  ! 350E..30E
   lat = -20.0_r8 + 40.0_r8 * random_uniform(r)
else
   lon = 360.0_r8 * random_uniform(r)
   lat = 75.0_r8 + 15.0_r8 * random_uniform(r)
endif
wv = int(3.0_r8 * random_uniform(r))
select case (wv)
   case (0); random_location = set_location((/ lon, lat, 1.0_r8, -1.0_r8 /))                          ! surface
   case (1); random_location = set_location((/ lon, lat, 10000.0_r8 + 90000.0_r8*random_uniform(r), 2.0_r8 /)) ! pressure
   case default; random_location = set_location((/ lon, lat, 20000.0_r8*random_uniform(r), 3.0_r8 /))   ! height
end select
end function random_location

!----------------------------------------------------------------------

subroutine check_schedule(s, num, l, rch, name)
type(batch_schedule_type), intent(in) :: s
integer,                   intent(in) :: num
type(location_type),       intent(in) :: l(:)
real(r8),                  intent(in) :: rch(:)
character(len=*),          intent(in) :: name

integer, allocatable :: brute(:), seen(:)
logical :: order_ok, disjoint_ok, lists_ok
integer :: i, j, b, k
real(r8) :: d

allocate(brute(num), seen(num))
order_ok = .true.; disjoint_ok = .true.

do i = 1, num
   b = 0
   do j = 1, i - 1
      d = horiz_dist(l(i), l(j))
      ! exact geometric touch must keep DART's order and never share a batch
      if (d < rch(i) + rch(j)) then
         if (s%batch_of(j) >= s%batch_of(i)) order_ok = .false.
      endif
      if (s%batch_of(i) == s%batch_of(j) .and. d < rch(i) + rch(j)) disjoint_ok = .false.
      if (batches_touch(d, rch(i), rch(j))) b = max(b, brute(j))
   enddo
   brute(i) = b + 1
enddo

lists_ok = (s%num_obs == num) .and. (s%batch_start(1) == 1) .and. &
           (s%batch_start(s%num_batches+1) == num + 1)
seen(:) = 0
if (lists_ok) then
   do b = 1, s%num_batches
      do k = s%batch_start(b), s%batch_start(b+1) - 1
         i = s%batch_obs(k)
         seen(i) = seen(i) + 1
         if (s%batch_of(i) /= b) lists_ok = .false.
         if (k > s%batch_start(b)) then
            if (s%batch_obs(k-1) >= i) lists_ok = .false.
         endif
      enddo
   enddo
   if (any(seen /= 1)) lists_ok = .false.
endif

call ok(order_ok,    name//': touching pairs keep DART order')
call ok(disjoint_ok, name//': no two observations in a batch touch')
call ok(all(brute == s%batch_of(1:num)), name//': equals brute-force schedule')
call ok(lists_ok,    name//': batch lists consistent')
call ok(s%max_batch_size > 1, name//': some batch has more than one observation')

deallocate(brute, seen)
end subroutine check_schedule

end program test_batch_schedule
