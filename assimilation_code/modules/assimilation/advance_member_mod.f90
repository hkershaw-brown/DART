! DART software - Copyright UCAR. This open source software is provided
! by UCAR, "as is", without charge, subject to all terms of use at
! http://www.image.ucar.edu/DAReS/DART/DART_download

!> The ensemble member that obs_model_mod's in-process advance (async = 0) is
!> advancing. A model_mod whose adv_1step hands the state to a model that keeps
!> each member's own state in memory (a coupled GPU model, for example) reads it
!> to know which member it advances. This module depends on nothing, so any
!> model_mod can use it.

module advance_member_mod

implicit none
private

public :: set_advancing_member, advancing_member

integer, save :: member = -1

contains

!> Set by advance_state before each member's adv_1step calls.
subroutine set_advancing_member(copy)
integer, intent(in) :: copy
member = copy
end subroutine set_advancing_member

!> The global ensemble index (1 to ens_size) of the member being advanced,
!> or -1 outside an in-process advance.
function advancing_member()
integer :: advancing_member
advancing_member = member
end function advancing_member

end module advance_member_mod
