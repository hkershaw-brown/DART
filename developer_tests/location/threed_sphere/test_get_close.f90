! DART software - Copyright UCAR. This open source software is provided
! by UCAR, "as is", without charge, subject to all terms of use at
! http://www.image.ucar.edu/DAReS/DART/DART_download

! Tests for the threed_sphere location module get_dist and get_close routines.
!
! get_close_obs results are compared against an exhaustive (brute force)
! search using get_dist, for several sets of locations (global, polar cap,
! regional) and a range of cutoff distances.
!
! Location sets that include the poles exercise the code in get_close_init
! that inverts the distance formula to find longitude offsets. There the
! argument to acos can be far outside [-1,1], see GitHub issue #1096.
! Build with floating point exception trapping (e.g. ifx -fpe0) to check
! that no invalid operations are performed.

program test_get_close

use types_mod,     only : r8, PI
use utilities_mod, only : initialize_utilities, finalize_utilities
use location_mod,  only : location_type, set_location, get_dist, VERTISSURFACE, &
                          get_close_type, get_close_init, get_close_obs, &
                          get_close_destroy

use test ! fortran-testanything

implicit none

integer, parameter :: NMAXDIST = 7
real(r8), parameter :: maxdist_list(NMAXDIST) = &
   (/ 0.01_r8, 0.05_r8, 0.2_r8, 1.0_r8, 3.0_r8, PI - 0.00005_r8, 3.5_r8 /)

type(location_type), allocatable :: locs(:)
character(len=128) :: msg
integer :: i

call initialize_utilities('test_get_close')

call plan(6 + 3*NMAXDIST)

!-------------------------------------------------------------------
! get_dist sanity checks
!-------------------------------------------------------------------
call ok(get_dist(loc(0.0_r8, 90.0_r8), loc(0.0_r8, -90.0_r8)) == PI, &
        'get_dist: north pole to south pole is PI')
call ok(get_dist(loc(123.0_r8, 45.0_r8), loc(123.0_r8, 45.0_r8)) == 0.0_r8, &
        'get_dist: same point is 0')
call ok(get_dist(loc(10.0_r8, 0.0_r8), loc(190.0_r8, 0.0_r8)) == PI, &
        'get_dist: antipodal points on equator is PI')
call ok(abs(get_dist(loc(0.0_r8, 0.0_r8), loc(90.0_r8, 0.0_r8)) - PI/2.0_r8) < 1.0e-12_r8, &
        'get_dist: 90 degrees along equator is PI/2')
call ok(get_dist(loc(10.0_r8, 45.0_r8), loc(10.0_r8+1.0e-13_r8, 45.0_r8)) >= 0.0_r8, &
        'get_dist: nearly identical points (acos argument rounds above 1)')
call ok(abs(get_dist(loc(0.0_r8, 89.0_r8), loc(180.0_r8, 89.0_r8)) - 2.0_r8*PI/180.0_r8) < 1.0e-12_r8, &
        'get_dist: across the north pole')

!-------------------------------------------------------------------
! get_close vs exhaustive search
!-------------------------------------------------------------------

! Global grid including both poles
call make_grid(0.0_r8, 355.0_r8, 5.0_r8, -90.0_r8, 90.0_r8, 5.0_r8)
do i = 1, NMAXDIST
   write(msg, '(A,F10.5)') 'get_close global grid with poles, maxdist = ', maxdist_list(i)
   call ok(get_close_matches_brute_force(maxdist_list(i)), trim(msg))
enddo
deallocate(locs)

! Polar cap: regional domain touching the north pole
call make_grid(0.0_r8, 358.0_r8, 2.0_r8, 60.0_r8, 90.0_r8, 1.0_r8)
do i = 1, NMAXDIST
   write(msg, '(A,F10.5)') 'get_close polar cap, maxdist = ', maxdist_list(i)
   call ok(get_close_matches_brute_force(maxdist_list(i)), trim(msg))
enddo
deallocate(locs)

! Regional domain away from the poles, not longitude cyclic
call make_grid(260.0_r8, 300.0_r8, 0.5_r8, 10.0_r8, 50.0_r8, 0.5_r8)
do i = 1, NMAXDIST
   write(msg, '(A,F10.5)') 'get_close regional, maxdist = ', maxdist_list(i)
   call ok(get_close_matches_brute_force(maxdist_list(i)), trim(msg))
enddo
deallocate(locs)

call finalize_utilities()

contains

!-------------------------------------------------------------------
! surface location from lon, lat in degrees
function loc(lon, lat)
real(r8), intent(in) :: lon, lat
type(location_type)  :: loc

loc = set_location(lon, lat, 0.0_r8, VERTISSURFACE)

end function loc

!-------------------------------------------------------------------
! fill module array locs with a regular lon/lat grid (degrees, inclusive)
subroutine make_grid(lon0, lon1, dlon, lat0, lat1, dlat)
real(r8), intent(in) :: lon0, lon1, dlon, lat0, lat1, dlat

integer :: nx, ny, ix, iy, n

nx = nint((lon1 - lon0)/dlon) + 1
ny = nint((lat1 - lat0)/dlat) + 1

allocate(locs(nx*ny))
n = 0
do iy = 1, ny
   do ix = 1, nx
      n = n + 1
      locs(n) = loc(lon0 + (ix-1)*dlon, lat0 + (iy-1)*dlat)
   enddo
enddo

end subroutine make_grid

!-------------------------------------------------------------------
! For a subset of base locations (every 7th location in locs plus the
! poles and points outside the domain) check that get_close_obs returns
! exactly the same set of locations as an exhaustive search.
function get_close_matches_brute_force(maxdist) result(matches)
real(r8), intent(in) :: maxdist
logical              :: matches

type(get_close_type) :: gc
type(location_type)  :: base
integer, allocatable :: qtys(:), types(:), close_ind(:)
real(r8), allocatable :: dist(:)
logical, allocatable :: in_gc(:), in_brute(:)
integer :: nlocs, nbase, ib, j, num_close
integer, parameter :: NEXTRA = 5
type(location_type) :: extra(NEXTRA)

extra(1) = loc(  0.0_r8,  90.0_r8)
extra(2) = loc(  0.0_r8, -90.0_r8)
extra(3) = loc(180.0_r8,   0.0_r8)
extra(4) = loc( 90.0_r8, -45.0_r8)
extra(5) = loc(359.99_r8, 89.99_r8)

nlocs = size(locs)
allocate(qtys(nlocs), types(nlocs), close_ind(nlocs), dist(nlocs), &
         in_gc(nlocs), in_brute(nlocs))
qtys  = 0
types = 0

call get_close_init(gc, nlocs, maxdist, locs)

matches = .true.
nbase = (nlocs + 6)/7 + NEXTRA

do ib = 1, nbase
   if (ib <= NEXTRA) then
      base = extra(ib)
   else
      base = locs(1 + 7*(ib - NEXTRA - 1))
   endif

   ! base_type < 0 (identity obs) uses the single default cutoff
   call get_close_obs(gc, base, -1, locs, qtys, types, num_close, close_ind, dist)

   in_gc = .false.
   do j = 1, num_close
      if (in_gc(close_ind(j))) matches = .false.  ! duplicate
      in_gc(close_ind(j)) = .true.
      if (dist(j) /= get_dist(base, locs(close_ind(j)))) matches = .false.
   enddo

   do j = 1, nlocs
      in_brute(j) = (get_dist(base, locs(j)) <= maxdist)
   enddo

   if (count(in_brute) /= num_close) matches = .false.
   if (any(in_gc .neqv. in_brute))   matches = .false.

   if (.not. matches) then
      write(*,'(A,I6,A,I8,A,I8)') '# mismatch for base ', ib, ': get_close found ', &
                                  num_close, ' brute force found ', count(in_brute)
      exit
   endif
enddo

call get_close_destroy(gc)
deallocate(qtys, types, close_ind, dist, in_gc, in_brute)

end function get_close_matches_brute_force

end program test_get_close
