! DART software - Copyright UCAR. This open source software is provided
! by UCAR, "as is", without charge, subject to all terms of use at
! http://www.image.ucar.edu/DAReS/DART/DART_download

!> Program to build an obs_sequence file from simulated observations.

program perfect_model_obs

use mpi_utilities_mod,     only : initialize_mpi_utilities, finalize_mpi_utilities
use perfect_model_obs_mod, only : perfect_main

implicit none

call initialize_mpi_utilities('perfect_model_obs')

call perfect_main()

! closes the log file.
call finalize_mpi_utilities()

end program perfect_model_obs
