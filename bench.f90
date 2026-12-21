! Compare run time of acos if vs clamp
! https://github.com/NCAR/DART/pull/1219
! No dart code in build, e.g.
!    gfortran bench.f90
!    ./a.out

module kernels
implicit none
integer, parameter :: r8 = selected_real_kind(12)
real(r8), parameter :: PI = 3.14159265358979323846_r8
contains

! original: branch on range
subroutine dist_branch(n, lat1, lat2, dlon, d)
integer, intent(in) :: n
real(r8), intent(in) :: lat1(n), lat2(n), dlon(n)
real(r8), intent(out) :: d(n)
integer :: i
real(r8) :: rtemp
do i = 1, n
   rtemp = sin(lat2(i))*sin(lat1(i)) + cos(lat2(i))*cos(lat1(i))*cos(dlon(i))
   if (rtemp < -1.0_r8) then
      d(i) = PI
   else if (rtemp > 1.0_r8) then
      d(i) = 0.0_r8
   else
      d(i) = acos(rtemp)
   endif
enddo
end subroutine

! new: clamp
subroutine dist_clamp(n, lat1, lat2, dlon, d)
integer, intent(in) :: n
real(r8), intent(in) :: lat1(n), lat2(n), dlon(n)
real(r8), intent(out) :: d(n)
integer :: i
real(r8) :: rtemp
do i = 1, n
   rtemp = sin(lat2(i))*sin(lat1(i)) + cos(lat2(i))*cos(lat1(i))*cos(dlon(i))
   d(i) = acos(max(-1.0_r8, min(1.0_r8, rtemp)))
enddo
end subroutine

! acos-only kernels, to isolate the branch/clamp cost from the trig
subroutine acos_branch(n, x, d)
integer, intent(in) :: n
real(r8), intent(in) :: x(n)
real(r8), intent(out) :: d(n)
integer :: i
do i = 1, n
   if (x(i) < -1.0_r8) then
      d(i) = PI
   else if (x(i) > 1.0_r8) then
      d(i) = 0.0_r8
   else
      d(i) = acos(x(i))
   endif
enddo
end subroutine

subroutine acos_clamp(n, x, d)
integer, intent(in) :: n
real(r8), intent(in) :: x(n)
real(r8), intent(out) :: d(n)
integer :: i
do i = 1, n
   d(i) = acos(max(-1.0_r8, min(1.0_r8, x(i))))
enddo
end subroutine
end module

program bench
use kernels
implicit none
integer, parameter :: n = 1000000, nrep = 50
real(r8), allocatable :: lat1(:), lat2(:), dlon(:), d1(:), d2(:), x(:)
integer :: rep, k
integer(8) :: t0, t1, rate
real(r8) :: tb, tc, s1, s2
character(len=16) :: label(2) = (/ 'in-range        ', '50% out-of-range' /)

allocate(lat1(n), lat2(n), dlon(n), d1(n), d2(n), x(n))
call random_seed()
call random_number(lat1); lat1 = (lat1 - 0.5_r8)*PI
call random_number(lat2); lat2 = (lat2 - 0.5_r8)*PI
call random_number(dlon); dlon = (dlon - 0.5_r8)*2.0_r8*PI

call system_clock(count_rate=rate)

! warm up
call dist_branch(n, lat1, lat2, dlon, d1); call dist_clamp(n, lat1, lat2, dlon, d2)

tb = 0; tc = 0; s1 = 0; s2 = 0
do rep = 1, nrep
   call system_clock(t0); call dist_branch(n, lat1, lat2, dlon, d1); call system_clock(t1)
   tb = tb + real(t1-t0, r8)/rate; s1 = s1 + d1(mod(rep,n)+1)
   call system_clock(t0); call dist_clamp (n, lat1, lat2, dlon, d2); call system_clock(t1)
   tc = tc + real(t1-t0, r8)/rate; s2 = s2 + d2(mod(rep,n)+1)
enddo
print '(A,F8.2,A,F8.2,A,SP,F7.2,SS,A,L2)', 'get_dist kernel   branch(ns/call)=', 1e9*tb/(n*nrep), &
      '  clamp=', 1e9*tc/(n*nrep), '  clamp vs branch=', 100.0_r8*(tc - tb)/tb, '%  identical=', all(d1 == d2)

do k = 1, 2
   call random_number(x)
   if (k == 1) then
      x = 2.0_r8*x - 1.0_r8            ! all in [-1,1]
   else
      x = 4.0_r8*x - 2.0_r8            ! half out of range
   endif
   call acos_branch(n, x, d1); call acos_clamp(n, x, d2)
   tb = 0; tc = 0
   do rep = 1, nrep
      call system_clock(t0); call acos_branch(n, x, d1); call system_clock(t1)
      tb = tb + real(t1-t0, r8)/rate; s1 = s1 + d1(mod(rep,n)+1)
      call system_clock(t0); call acos_clamp (n, x, d2); call system_clock(t1)
      tc = tc + real(t1-t0, r8)/rate; s2 = s2 + d2(mod(rep,n)+1)
   enddo
   print '(A,A,A,F8.2,A,F8.2,A,SP,F7.2,SS,A,L2)', 'acos only ', label(k), ' branch(ns/call)=', 1e9*tb/(n*nrep), &
         '  clamp=', 1e9*tc/(n*nrep), '  clamp vs branch=', 100.0_r8*(tc - tb)/tb, '%  identical=', all(d1 == d2)
enddo
print '(A)', '(clamp vs branch: positive = clamp slower, negative = clamp faster)'
if (s1 /= s2) print *, 'checksum differs', s1, s2
end program
