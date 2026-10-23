! DART software - Copyright UCAR. This open source software is provided
! by UCAR, "as is", without charge, subject to all terms of use at
! http://www.image.ucar.edu/DAReS/DART/DART_download

! ailes (DATA_ASSIMILATION_PLAN.md DA9, DA-D8): GOES ABI infrared brightness temperatures by CRTM v3
! (https://github.com/JCSDA/CRTMv3), on DART's CPU tasks.
!
! Each observation carries its ABI channel (7-16) and the satellite's and the sun's zenith and azimuth angles at
! the observation (degrees; the converter's). Its forward operator builds every member's column at the
! observation's horizontal location from the model's levels (model_interpolate at VERTISLEVEL 1, 2, ...: pressure,
! temperature, water vapour mixing ratio; the levels below the terrain and above the top fail and are left out),
! with the 2 m temperature as the land's skin temperature and the surface pressure as the column's bottom. CRTM
! extends the column above the model's top from its US standard climatology. Ozone is the US standard profile.
! CRTM then gives each member's brightness temperature (K) in one call for the channel.
!
! Clear sky (DA9a); the surface is land of one type (obs_def_crtm_nml land_type, NPOESS classes). Skin
! temperature, the land-water mask and clouds with TEMPO's effective radii come later (DA9c).
!
! obs_def_crtm_nml:
!   coefficient_path  CRTM's coefficient files (SpcCoeff, TauCoeff, the emissivity files), ending in '/'
!   sensor_ids        the CRTM sensors initialized, in order: GOES_16_ABI_TB uses 'abi_g16', GOES_18_ABI_TB
!                     'abi_g18' and GOES_19_ABI_TB 'abi_g19' (each needs its coefficient files)
!   land_type         NPOESS land class (13: grass and scrub)
!   max_levels        the model levels tried from the bottom
!   min_levels        fewer valid levels than this fail (istatus 2)
!   dump_limit        each task writes the CRTM inputs and results of its first dump_limit columns (every
!                     member) to crtm_columns_<task>.txt, for tools/dart/crtm/crtm_columns.f90's bitwise check
!
! The members' forward operators (DATA_ASSIMILATION_PLAN.md §4.3.1 P1, les_da's member_fo) build their own columns
! (the same levels) and call ailes_crtm_tb, which shares the columns-to-CRTM code (columns_to_tb); DART's tasks
! give them each observation's metadata (ailes_abi_metadata). The member servers are not DART tasks: they read
! obs_def_crtm_nml themselves, and report failures on standard error.

! BEGIN DART PREPROCESS TYPE DEFINITIONS
! GOES_16_ABI_TB, QTY_BRIGHTNESS_TEMPERATURE
! GOES_18_ABI_TB, QTY_BRIGHTNESS_TEMPERATURE
! GOES_19_ABI_TB, QTY_BRIGHTNESS_TEMPERATURE
! END DART PREPROCESS TYPE DEFINITIONS

! BEGIN DART PREPROCESS USE OF SPECIAL OBS_DEF MODULE
!  use obs_def_crtm_mod, only : get_expected_abi_tb, read_abi_tb, write_abi_tb, interactive_abi_tb
! END DART PREPROCESS USE OF SPECIAL OBS_DEF MODULE

! BEGIN DART PREPROCESS GET_EXPECTED_OBS_FROM_DEF
!  case(GOES_16_ABI_TB, GOES_18_ABI_TB, GOES_19_ABI_TB)
!     call get_expected_abi_tb(state_handle, ens_size, location, obs_def%key, obs_kind_ind, expected_obs, istatus)
! END DART PREPROCESS GET_EXPECTED_OBS_FROM_DEF

! BEGIN DART PREPROCESS READ_OBS_DEF
!  case(GOES_16_ABI_TB, GOES_18_ABI_TB, GOES_19_ABI_TB)
!     call read_abi_tb(obs_def%key, ifile, fform)
! END DART PREPROCESS READ_OBS_DEF

! BEGIN DART PREPROCESS WRITE_OBS_DEF
!  case(GOES_16_ABI_TB, GOES_18_ABI_TB, GOES_19_ABI_TB)
!     call write_abi_tb(obs_def%key, ifile, fform)
! END DART PREPROCESS WRITE_OBS_DEF

! BEGIN DART PREPROCESS INTERACTIVE_OBS_DEF
!  case(GOES_16_ABI_TB, GOES_18_ABI_TB, GOES_19_ABI_TB)
!     call interactive_abi_tb(obs_def%key)
! END DART PREPROCESS INTERACTIVE_OBS_DEF

! BEGIN DART PREPROCESS MODULE CODE
module obs_def_crtm_mod

use            types_mod, only : r8, MISSING_R8, deg2rad
use        utilities_mod, only : error_handler, E_ERR, E_MSG, find_namelist_in_file, check_namelist_read, &
                                 do_nml_file, do_nml_term, nmlfileunit, ascii_file_format
use         location_mod, only : location_type, get_location, set_location, VERTISLEVEL, VERTISSURFACE
use      assim_model_mod, only : interpolate
use         obs_kind_mod, only : QTY_PRESSURE, QTY_TEMPERATURE, QTY_VAPOR_MIXING_RATIO, QTY_SURFACE_PRESSURE, &
                                 QTY_2M_TEMPERATURE, GOES_16_ABI_TB, GOES_18_ABI_TB, GOES_19_ABI_TB
use ensemble_manager_mod, only : ensemble_type
use    mpi_utilities_mod, only : my_task_id
use        iso_c_binding, only : c_int, c_double

use CRTM_Module, only : fp, CRTM_SUCCESS => SUCCESS, CRTM_ChannelInfo_type, CRTM_Atmosphere_type, &
                        CRTM_Surface_type, CRTM_Geometry_type, CRTM_RTSolution_type, CRTM_Init, CRTM_Forward, &
                        CRTM_ChannelInfo_Subset, CRTM_Atmosphere_Create, CRTM_Atmosphere_Destroy, &
                        CRTM_Atmosphere_Associated, CRTM_Geometry_SetValue, H2O_ID, O3_ID, &
                        MASS_MIXING_RATIO_UNITS, VOLUME_MIXING_RATIO_UNITS, US_STANDARD_ATMOSPHERE

implicit none
private

public :: get_expected_abi_tb, read_abi_tb, write_abi_tb, interactive_abi_tb, set_abi_tb, get_abi_tb, &
          ailes_abi_metadata, ailes_crtm_tb, ailes_crtm_max_levels

character(len=*), parameter :: source = 'obs_def_crtm_mod.f90'

! An observation's metadata: ABI channel, satellite and sun zenith and azimuth angles (degrees).
type abi_metadata
   integer  :: channel = 0
   real(r8) :: sat_zenith = MISSING_R8, sat_azimuth = MISSING_R8, sun_zenith = MISSING_R8, sun_azimuth = MISSING_R8
end type abi_metadata
type(abi_metadata), allocatable :: abi(:)
integer :: num_abi = 0

character(len=256) :: coefficient_path = './'
character(len=32)  :: sensor_ids(8) = (/ 'abi_g19', '       ', '       ', '       ', '       ', '       ', &
                                         '       ', '       ' /)
integer            :: land_type = 13
integer            :: max_levels = 200
integer            :: min_levels = 20
integer            :: dump_limit = 0
namelist /obs_def_crtm_nml/ coefficient_path, sensor_ids, land_type, max_levels, min_levels, dump_limit

logical :: module_initialized = .false.
logical :: crtm_initialized = .false.
integer :: n_sensors = 0
type(CRTM_ChannelInfo_type), allocatable :: channel_info(:)
integer :: dumped = 0, dump_unit = 0
logical :: dump_open = .false.  ! newunit's numbers are negative: the open file needs its own flag
logical :: member_failed = .false.  ! the member servers' namelist or CRTM_Init failed

! Geostationary geometry (km): Earth's radius and the satellite's height, for the scan angle.
real(r8), parameter :: EARTH_RADIUS = 6371.0_r8, GEO_HEIGHT = 35786.0_r8

! The US standard atmosphere's ozone (ppmv) against pressure (hPa), interpolated in log pressure.
integer,  parameter :: N_O3 = 12
real(r8), parameter :: O3_P(N_O3) = (/ 1013.0_r8, 700.0_r8, 500.0_r8, 300.0_r8, 200.0_r8, 150.0_r8, 100.0_r8, &
                                       70.0_r8, 50.0_r8, 30.0_r8, 20.0_r8, 10.0_r8 /)
real(r8), parameter :: O3_V(N_O3) = (/ 0.03_r8, 0.04_r8, 0.05_r8, 0.08_r8, 0.2_r8, 0.5_r8, 1.0_r8, 2.0_r8, &
                                       3.5_r8, 5.5_r8, 7.0_r8, 8.0_r8 /)

contains

!-----------------------------------------------------------------------

subroutine initialize_module()

integer :: iunit, io

module_initialized = .true.
call find_namelist_in_file('input.nml', 'obs_def_crtm_nml', iunit)
read(iunit, nml = obs_def_crtm_nml, iostat = io)
call check_namelist_read(iunit, io, 'obs_def_crtm_nml')
if (do_nml_file()) write(nmlfileunit, nml = obs_def_crtm_nml)
if (do_nml_term()) write(     *     , nml = obs_def_crtm_nml)
n_sensors = count(len_trim(sensor_ids) > 0)
if (n_sensors == 0) call error_handler(E_ERR, 'initialize_module', 'obs_def_crtm_nml lists no sensor_ids', source)
allocate(abi(1000))

end subroutine initialize_module

!-----------------------------------------------------------------------

! CRTM's initialization, at the first forward operator (not for reading or writing observations).
subroutine initialize_crtm()

integer :: status

if (.not. module_initialized) call initialize_module()
crtm_initialized = .true.
allocate(channel_info(n_sensors))
status = CRTM_Init(sensor_ids(1:n_sensors), channel_info, File_Path = trim(coefficient_path), &
                   Load_CloudCoeff = .false., Load_AerosolCoeff = .false., Quiet = .true.)
if (status /= CRTM_SUCCESS) call error_handler(E_ERR, 'initialize_crtm', &
   'CRTM_Init failed for the sensors of obs_def_crtm_nml with coefficients in '//trim(coefficient_path), source)

end subroutine initialize_crtm

!-----------------------------------------------------------------------

! This observation type's CRTM sensor (its position in sensor_ids), or 0.
integer function sensor_index(obs_type)

integer, intent(in) :: obs_type
character(len=32) :: wanted
integer :: i

sensor_index = 0
if (obs_type == GOES_16_ABI_TB) then
   wanted = 'abi_g16'
else if (obs_type == GOES_18_ABI_TB) then
   wanted = 'abi_g18'
else if (obs_type == GOES_19_ABI_TB) then
   wanted = 'abi_g19'
else
   return
endif
do i = 1, n_sensors
   if (trim(sensor_ids(i)) == trim(wanted)) sensor_index = i
end do

end function sensor_index

!-----------------------------------------------------------------------

subroutine set_abi_tb(key, channel, sat_zenith, sat_azimuth, sun_zenith, sun_azimuth)

integer,  intent(out) :: key
integer,  intent(in)  :: channel
real(r8), intent(in)  :: sat_zenith, sat_azimuth, sun_zenith, sun_azimuth

type(abi_metadata), allocatable :: grown(:)

if (.not. module_initialized) call initialize_module()
if (num_abi >= size(abi)) then
   allocate(grown(2 * size(abi)))
   grown(1:num_abi) = abi(1:num_abi)
   call move_alloc(grown, abi)
endif
num_abi = num_abi + 1
key = num_abi
abi(key)%channel     = channel
abi(key)%sat_zenith  = sat_zenith
abi(key)%sat_azimuth = sat_azimuth
abi(key)%sun_zenith  = sun_zenith
abi(key)%sun_azimuth = sun_azimuth

end subroutine set_abi_tb

!-----------------------------------------------------------------------

subroutine get_abi_tb(key, channel, sat_zenith, sat_azimuth, sun_zenith, sun_azimuth)

integer,  intent(in)  :: key
integer,  intent(out) :: channel
real(r8), intent(out) :: sat_zenith, sat_azimuth, sun_zenith, sun_azimuth

call check_key(key, 'get_abi_tb')
channel     = abi(key)%channel
sat_zenith  = abi(key)%sat_zenith
sat_azimuth = abi(key)%sat_azimuth
sun_zenith  = abi(key)%sun_zenith
sun_azimuth = abi(key)%sun_azimuth

end subroutine get_abi_tb

!-----------------------------------------------------------------------

subroutine check_key(key, routine)

integer,          intent(in) :: key
character(len=*), intent(in) :: routine
character(len=128) :: msg

if (key < 1 .or. key > num_abi) then
   write(msg, '(A,I10,A,I10)') 'key ', key, ' outside 1 to ', num_abi
   call error_handler(E_ERR, routine, msg, source)
endif

end subroutine check_key

!-----------------------------------------------------------------------

! The obs_seq record (after the location): 'abi', then channel and the four angles, then the key (discarded on
! reading: set_abi_tb makes a new one).
subroutine read_abi_tb(key, ifile, fform)

integer,          intent(out)          :: key
integer,          intent(in)           :: ifile
character(len=*), intent(in), optional :: fform

character(len=8) :: header
integer  :: channel, oldkey
real(r8) :: angles(4)

if (.not. module_initialized) call initialize_module()
if (ascii_file_format(fform)) then
   read(ifile, '(a8)') header
   if (trim(adjustl(header)) /= 'abi') call error_handler(E_ERR, 'read_abi_tb', &
      'expected the header "abi", got "'//trim(header)//'"', source)
   read(ifile, *) channel, angles
   read(ifile, *) oldkey
else
   read(ifile) channel, angles
   read(ifile) oldkey
endif
call set_abi_tb(key, channel, angles(1), angles(2), angles(3), angles(4))

end subroutine read_abi_tb

!-----------------------------------------------------------------------

subroutine write_abi_tb(key, ifile, fform)

integer,          intent(in)           :: key, ifile
character(len=*), intent(in), optional :: fform

call check_key(key, 'write_abi_tb')
if (ascii_file_format(fform)) then
   write(ifile, '(a)') 'abi'
   write(ifile, '(I4,4ES25.16)') abi(key)%channel, abi(key)%sat_zenith, abi(key)%sat_azimuth, &
                                 abi(key)%sun_zenith, abi(key)%sun_azimuth
   write(ifile, *) key
else
   write(ifile) abi(key)%channel, abi(key)%sat_zenith, abi(key)%sat_azimuth, abi(key)%sun_zenith, &
                abi(key)%sun_azimuth
   write(ifile) key
endif

end subroutine write_abi_tb

!-----------------------------------------------------------------------

subroutine interactive_abi_tb(key)

integer, intent(out) :: key
integer  :: channel
real(r8) :: angles(4)

write(*, *) 'ABI channel (7-16), satellite zenith and azimuth, sun zenith and azimuth (degrees):'
read(*, *) channel, angles
call set_abi_tb(key, channel, angles(1), angles(2), angles(3), angles(4))

end subroutine interactive_abi_tb

!-----------------------------------------------------------------------

! Every member's brightness temperature (K) for this observation. istatus: 1 no sensor for the type, 2 too few
! valid levels in the column, 3 no surface fields, 4 CRTM failed.
subroutine get_expected_abi_tb(state_handle, ens_size, location, key, obs_type, val, istatus)

type(ensemble_type), intent(in)  :: state_handle
integer,             intent(in)  :: ens_size
type(location_type), intent(in)  :: location
integer,             intent(in)  :: key, obs_type
real(r8),            intent(out) :: val(ens_size)
integer,             intent(out) :: istatus(ens_size)

real(r8) :: loc(3), p(ens_size), t(ens_size), q(ens_size), angles(4, ens_size)
real(r8), allocatable :: pc(:, :), tc(:, :), qc(:, :)
real(r8) :: psfc(ens_size), t2(ens_size)
integer  :: k, n, m, isensor, st(ens_size), st2(ens_size), nlev(ens_size)
type(location_type) :: level_loc

if (.not. crtm_initialized) call initialize_crtm()
call check_key(key, 'get_expected_abi_tb')
val(:) = MISSING_R8
istatus(:) = 1
isensor = sensor_index(obs_type)
if (isensor == 0) return

! The column, bottom up: the levels where every member has pressure, temperature and water vapour.
loc = get_location(location)
allocate(pc(max_levels, ens_size), tc(max_levels, ens_size), qc(max_levels, ens_size))
n = 0
do k = 1, max_levels
   level_loc = set_location(loc(1), loc(2), real(k, r8), VERTISLEVEL)
   call interpolate(state_handle, ens_size, level_loc, QTY_PRESSURE, p, st)
   if (all(st == 0)) call interpolate(state_handle, ens_size, level_loc, QTY_TEMPERATURE, t, st)
   if (all(st == 0)) call interpolate(state_handle, ens_size, level_loc, QTY_VAPOR_MIXING_RATIO, q, st)
   if (any(st /= 0)) then
      if (n > 0) exit  ! above the top (or a gap): the column ends
      cycle            ! below the terrain
   endif
   n = n + 1
   pc(n, :) = p
   tc(n, :) = t
   qc(n, :) = q
end do
istatus(:) = 2
if (n < min_levels) return
! At the surface with no station height: model_mod then skips its station-height check (|z - terrain| > 300 m
! rejected every column over the high plains, job 7917918).
level_loc = set_location(loc(1), loc(2), MISSING_R8, VERTISSURFACE)
call interpolate(state_handle, ens_size, level_loc, QTY_SURFACE_PRESSURE, psfc, st)
call interpolate(state_handle, ens_size, level_loc, QTY_2M_TEMPERATURE, t2, st2)
istatus(:) = 3
if (any(st /= 0) .or. any(st2 /= 0)) return

nlev(:) = n
do m = 1, ens_size
   angles(:, m) = (/ abi(key)%sat_zenith, abi(key)%sat_azimuth, abi(key)%sun_zenith, abi(key)%sun_azimuth /)
end do
call columns_to_tb(ens_size, nlev, pc, tc, qc, psfc, t2, isensor, abi(key)%channel, angles, val, istatus, key)

end subroutine get_expected_abi_tb

!-----------------------------------------------------------------------

! Brightness temperatures (K) for one channel of sensor isensor of nprof columns, bottom up (pc, tc, qc: Pa, K,
! kg/kg by level and column; column i has nlev(i) levels), with the surface pressure (Pa), the 2 m temperature (K)
! and each column's angles (satellite zenith and azimuth, sun zenith and azimuth, degrees): one CRTM call, then the
! columns one at a time if it fails. status(i): 0, 2 fewer than min_levels levels, 4 CRTM failed. key > 0 (DART's
! operator, every column the observation's): the column dump.
subroutine columns_to_tb(nprof, nlev, pc, tc, qc, psfc, t2, isensor, channel, angles, tb, status, key)

integer,  intent(in)  :: nprof, nlev(nprof), isensor, channel, key
real(r8), intent(in)  :: pc(:, :), tc(:, :), qc(:, :), psfc(nprof), t2(nprof), angles(4, nprof)
real(r8), intent(out) :: tb(nprof)
integer,  intent(out) :: status(nprof)

integer, allocatable :: good(:)
integer :: i
logical :: ok

tb(:) = MISSING_R8
status(:) = 2
good = pack((/ (i, i = 1, nprof) /), nlev >= min_levels)
if (size(good) == 0) return
status(good) = 4
if (crtm_profiles(good)) return
if (size(good) == 1) return
do i = 1, size(good)
   ok = crtm_profiles(good(i:i))
end do

contains

! CRTM for the columns idx; true when it succeeded (their tb and status set).
logical function crtm_profiles(idx)

integer, intent(in) :: idx(:)

type(CRTM_Atmosphere_type) :: atm(size(idx))
type(CRTM_Surface_type)    :: sfc(size(idx))
type(CRTM_Geometry_type)   :: geometry(size(idx))
type(CRTM_RTSolution_type) :: rts(1, size(idx))
real(r8) :: scan(size(idx)), val(size(idx))
integer  :: m, i, j, k, n, crtm_status

crtm_profiles = .false.
! CRTM's profiles, top down (hPa, K, g/kg, ppmv), and their surfaces and geometry.
call CRTM_Atmosphere_Create(atm, nlev(idx), 2, 0, 0)
if (any(.not. CRTM_Atmosphere_Associated(atm))) then
   call CRTM_Atmosphere_Destroy(atm)
   return
endif
do m = 1, size(idx)
   i = idx(m)
   n = nlev(i)
   atm(m)%Climatology = US_STANDARD_ATMOSPHERE
   atm(m)%Absorber_Id(1:2) = (/ H2O_ID, O3_ID /)
   atm(m)%Absorber_Units(1:2) = (/ MASS_MIXING_RATIO_UNITS, VOLUME_MIXING_RATIO_UNITS /)
   do j = 1, n
      k = n + 1 - j
      atm(m)%Pressure(j)      = real(pc(k, i) / 100.0_r8, fp)
      atm(m)%Temperature(j)   = real(tc(k, i), fp)
      atm(m)%Absorber(j, 1)   = real(max(qc(k, i), 0.0_r8) * 1000.0_r8, fp)
      atm(m)%Absorber(j, 2)   = real(ozone(pc(k, i) / 100.0_r8), fp)
   end do
   do j = 1, n - 1
      atm(m)%Level_Pressure(j) = sqrt(atm(m)%Pressure(j) * atm(m)%Pressure(j + 1))
   end do
   if (n > 1) then
      atm(m)%Level_Pressure(0) = atm(m)%Pressure(1)**2 / atm(m)%Level_Pressure(1)
      atm(m)%Level_Pressure(n) = atm(m)%Pressure(n)**2 / atm(m)%Level_Pressure(n - 1)
   endif
   if (psfc(i) / 100.0_r8 > atm(m)%Pressure(n)) atm(m)%Level_Pressure(n) = real(psfc(i) / 100.0_r8, fp)
   sfc(m)%Land_Coverage    = 1.0_fp
   sfc(m)%Land_Type        = land_type
   sfc(m)%Land_Temperature = real(t2(i), fp)
   scan(m) = asin(EARTH_RADIUS / (EARTH_RADIUS + GEO_HEIGHT) * sin(angles(1, i) * deg2rad)) / deg2rad
   if (angles(3, i) /= MISSING_R8 .and. angles(4, i) /= MISSING_R8) then
      call CRTM_Geometry_SetValue(geometry(m), Sensor_Zenith_Angle = real(angles(1, i), fp), &
                                  Sensor_Azimuth_Angle = real(angles(2, i), fp), &
                                  Sensor_Scan_Angle = real(scan(m), fp), &
                                  Source_Zenith_Angle = real(angles(3, i), fp), &
                                  Source_Azimuth_Angle = real(angles(4, i), fp))
   else
      call CRTM_Geometry_SetValue(geometry(m), Sensor_Zenith_Angle = real(angles(1, i), fp), &
                                  Sensor_Azimuth_Angle = real(angles(2, i), fp), &
                                  Sensor_Scan_Angle = real(scan(m), fp))
   endif
end do
crtm_status = CRTM_ChannelInfo_Subset(channel_info(isensor), Channel_Subset = (/ channel /))
if (crtm_status == CRTM_SUCCESS) crtm_status = CRTM_Forward(atm, sfc, geometry, channel_info(isensor:isensor), rts)
if (crtm_status == CRTM_SUCCESS) then
   do m = 1, size(idx)
      val(m) = real(rts(1, m)%Brightness_Temperature, r8)
      tb(idx(m)) = val(m)
      status(idx(m)) = 0
   end do
   crtm_profiles = .true.
   if (key > 0 .and. size(idx) == nprof .and. dumped < dump_limit) &
      call dump_column(key, isensor, atm, sfc, scan(1), val)
endif
call CRTM_Atmosphere_Destroy(atm)

end function crtm_profiles

end subroutine columns_to_tb

!-----------------------------------------------------------------------

!> ailes (DATA_ASSIMILATION_PLAN.md §4.3.1 P1): an observation's channel and angles (satellite zenith and azimuth,
!> sun zenith and azimuth, degrees), for the members' operators. On DART's tasks.
subroutine ailes_abi_metadata(key, channel, angles) bind(C, name='ailes_abi_metadata')

integer(c_int), value       :: key
integer(c_int), intent(out) :: channel
real(c_double), intent(out) :: angles(4)

call check_key(key, 'ailes_abi_metadata')
channel = abi(key)%channel
angles  = (/ abi(key)%sat_zenith, abi(key)%sat_azimuth, abi(key)%sun_zenith, abi(key)%sun_azimuth /)

end subroutine ailes_abi_metadata

!-----------------------------------------------------------------------

!> ailes (DATA_ASSIMILATION_PLAN.md §4.3.1 P1): the members' operator: brightness temperatures (K) of nprof columns
!> for one channel of an observation type, by columns_to_tb (DART's operator's code). Columns bottom up (p, t, q:
!> Pa, K, kg/kg, maxlev by nprof; column i has nlev(i) levels, 0 where the member's column failed); angles as
!> ailes_abi_metadata's. status(i): 0, 1 no sensor (or the namelist or CRTM_Init failed), 2 too few levels, 4 CRTM
!> failed. On the member servers.
subroutine ailes_crtm_tb(nprof, maxlev, nlev, p, t, q, psfc, t2, obs_type, channel, angles, tb, status) &
   bind(C, name='ailes_crtm_tb')

integer(c_int), value       :: nprof, maxlev, obs_type, channel
integer(c_int), intent(in)  :: nlev(nprof)
real(c_double), intent(in)  :: p(maxlev, nprof), t(maxlev, nprof), q(maxlev, nprof), psfc(nprof), t2(nprof)
real(c_double), intent(in)  :: angles(4, nprof)
real(c_double), intent(out) :: tb(nprof)
integer(c_int), intent(out) :: status(nprof)

integer :: isensor, st(nprof)
real(r8) :: val(nprof)

tb(:) = MISSING_R8
status(:) = 1
if (.not. member_crtm()) return
isensor = sensor_index(obs_type)
if (isensor == 0) return
call columns_to_tb(nprof, int(nlev), p, t, q, psfc, t2, isensor, channel, angles, val, st, 0)
tb = val
status = st

end subroutine ailes_crtm_tb

!-----------------------------------------------------------------------

!> ailes (DATA_ASSIMILATION_PLAN.md §4.3.1 P1): obs_def_crtm_nml's max_levels, for the members' columns; 0 when the
!> namelist or CRTM_Init failed. On the member servers.
integer(c_int) function ailes_crtm_max_levels() bind(C, name='ailes_crtm_max_levels')

ailes_crtm_max_levels = 0
if (member_crtm()) ailes_crtm_max_levels = max_levels

end function ailes_crtm_max_levels

!-----------------------------------------------------------------------

! The member servers' CRTM: obs_def_crtm_nml from input.nml (the servers are not DART tasks: no DART utilities),
! then CRTM_Init. False when either fails (reported once on standard error).
logical function member_crtm()

character(len=256) :: line
integer :: iunit, io, crtm_status

member_crtm = crtm_initialized
if (crtm_initialized .or. member_failed) return
member_failed = .true.
if (.not. module_initialized) then
   open(newunit = iunit, file = 'input.nml', status = 'old', action = 'read', iostat = io)
   if (io /= 0) then
      write(0, '(A)') 'obs_def_crtm_mod: member operators: no input.nml'
      return
   endif
   do  ! position at the group, as DART's find_namelist_in_file
      read(iunit, '(A)', iostat = io) line
      if (io /= 0) exit
      if (index(adjustl(line), '&obs_def_crtm_nml') == 1) exit
   end do
   if (io == 0) then
      backspace(iunit)
      read(iunit, nml = obs_def_crtm_nml, iostat = io)
   endif
   close(iunit)
   if (io /= 0) then
      write(0, '(A,I0)') 'obs_def_crtm_mod: member operators: reading obs_def_crtm_nml failed, iostat ', io
      return
   endif
   module_initialized = .true.
   n_sensors = count(len_trim(sensor_ids) > 0)
   allocate(abi(1000))
endif
if (n_sensors == 0) then
   write(0, '(A)') 'obs_def_crtm_mod: member operators: obs_def_crtm_nml lists no sensor_ids'
   return
endif
allocate(channel_info(n_sensors))
crtm_status = CRTM_Init(sensor_ids(1:n_sensors), channel_info, File_Path = trim(coefficient_path), &
                        Load_CloudCoeff = .false., Load_AerosolCoeff = .false., Quiet = .true.)
if (crtm_status /= CRTM_SUCCESS) then
   write(0, '(A)') 'obs_def_crtm_mod: member operators: CRTM_Init failed with coefficients in '// &
                   trim(coefficient_path)
   return
endif
crtm_initialized = .true.
member_failed = .false.
member_crtm = .true.

end function member_crtm

!-----------------------------------------------------------------------

! The US standard atmosphere's ozone at pressure pres (hPa), ppmv.
real(r8) function ozone(pres)

real(r8), intent(in) :: pres
integer  :: i
real(r8) :: w

if (pres >= O3_P(1)) then
   ozone = O3_V(1)
   return
endif
if (pres <= O3_P(N_O3)) then
   ozone = O3_V(N_O3)
   return
endif
do i = 1, N_O3 - 1
   if (pres <= O3_P(i) .and. pres >= O3_P(i + 1)) exit
end do
w = log(O3_P(i) / pres) / log(O3_P(i) / O3_P(i + 1))
ozone = O3_V(i) + w * (O3_V(i + 1) - O3_V(i))

end function ozone

!-----------------------------------------------------------------------

! A column's CRTM inputs and results for every member, exactly (17 significant digits).
subroutine dump_column(key, isensor, atm, sfc, scan, val)

integer,                    intent(in) :: key, isensor
type(CRTM_Atmosphere_type), intent(in) :: atm(:)
type(CRTM_Surface_type),    intent(in) :: sfc(:)
real(r8),                   intent(in) :: scan, val(:)

character(len=64) :: name
integer :: m, j

if (.not. dump_open) then
   write(name, '(A,I5.5,A)') 'crtm_columns_', my_task_id(), '.txt'
   open(newunit = dump_unit, file = name, status = 'replace', action = 'write')
   dump_open = .true.
endif
dumped = dumped + 1
do m = 1, size(atm)
   write(dump_unit, '(A,1X,A,4I8)') 'COLUMN', trim(sensor_ids(isensor)), key, m, abi(key)%channel, atm(m)%n_Layers
   write(dump_unit, '(5ES25.16)') abi(key)%sat_zenith, abi(key)%sat_azimuth, scan, abi(key)%sun_zenith, &
                                  abi(key)%sun_azimuth
   write(dump_unit, '(I4,ES25.16)') sfc(m)%Land_Type, sfc(m)%Land_Temperature
   write(dump_unit, '(4ES25.16)') atm(m)%Level_Pressure(0:atm(m)%n_Layers)
   do j = 1, atm(m)%n_Layers
      write(dump_unit, '(4ES25.16)') atm(m)%Pressure(j), atm(m)%Temperature(j), atm(m)%Absorber(j, 1), &
                                     atm(m)%Absorber(j, 2)
   end do
   write(dump_unit, '(A,ES25.16)') 'TB', val(m)
end do
flush(dump_unit)

end subroutine dump_column

end module obs_def_crtm_mod
! END DART PREPROCESS MODULE CODE
