!::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
!
!    This file is part of ICTP RegCM.
!
!    Use of this source code is governed by an MIT-style license that can
!    be found in the LICENSE file or at
!
!         https://opensource.org/licenses/MIT.
!
!    ICTP RegCM is distributed in the hope that it will be useful,
!    but WITHOUT ANY WARRANTY; without even the implied warranty of
!    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
!
!::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::

program regcm
!
!**********************************************************************
!
!     Used module declarations
!
!**********************************************************************
!
  use mod_intkinds
  use mod_realkinds
  use mod_date
  use mod_stdio
  use mod_constants
  use mod_dynparam
  use mod_regcm_interface
  use mod_runparams
  use mod_mppparam, only : comm_walltime, maxall, minall, sumall
  use mod_commtimers, only : gather_walltime, clm_gather_walltime, &
                             clm_read_walltime
  use mod_iotimers, only : io_tag_worker_walltime, io_tag_main_walltime, &
                               io_tag_out_init, io_tag_out_run, &
                               io_tag_clm_hist, io_tag_icbc_init, &
                               io_tag_icbc_run, io_aux_clm, io_aux_radclim, &
                               domain_io_read_walltime, &
                               aux_init_io_read_walltime, &
                               aux_run_io_read_walltime, &
                               async_main_init_io_read_walltime, &
                               async_main_run_io_read_walltime
#ifndef MPI_SERIAL
  use mpi_f08
#endif
#ifdef OASIS
  use mod_oasis_interface
#endif

  implicit none

  real(rk8) :: timestr, timeend
  type(rcm_time_interval) :: tdif
  integer(ik4) :: ierr, iprov
  integer(ik4) :: bench_myid
  real(rk8) :: t_init_start, t_init_end, t_run_start, t_run_end
  real(rk8), dimension(5) :: comm_loc, comm_min, comm_sum, comm_max
  character(len=10), dimension(5), parameter :: comm_name = &
    [ 'COMM      ', 'INIT_COMM ', 'GATHER    ', 'CLM_GATHER', 'CLM_READ  ' ]
  integer(ik4) :: icomm
  real(rk8) :: sav_io_max
  real(rk8), dimension(10) :: io_sum, io_max10
  integer(ik4) :: iotimer
#ifdef OASIS
  integer :: localCommunicator
#endif
#ifdef MPI_SERIAL
  include 'mpif.h'
  integer(ik4), parameter :: mpi_thread_single = 0
#endif
!
!**********************************************************************
!
! Model Initialization
!
!**********************************************************************
!
#ifndef OASIS
  call mpi_init_thread(mpi_thread_funneled,iprov,ierr)
  if ( ierr /= mpi_success ) then
    write(stderr,*) 'Cannot initilize MPI'
    stop
  end if
  call mpi_comm_rank(mpi_comm_world,bench_myid,ierr)
  t_init_start = mpi_wtime()
  call RCM_initialize()
#else
  !
  ! OASIS Initialization
  !
  call oasisxregcm_init(localCommunicator)
  call mpi_comm_rank(mpi_comm_world,bench_myid,ierr)
  t_init_start = mpi_wtime()
  call RCM_initialize(localCommunicator)
#endif
  t_init_end = mpi_wtime()
  comm_loc(2) = comm_walltime
  if ( bench_myid == 0 ) then
    write(stdout,'(a,f14.3)') 'INIT_WALLTIME=', t_init_end - t_init_start
    write(stdout,'(a,f14.3)') 'INIT_IO_READ_WALLTIME=', init_io_read_walltime
    write(stdout,'(a,f14.3)') 'INIT_IO_WRITE_WALLTIME=', init_io_write_walltime
  end if
!
!**********************************************************************
!
! Model Run
!
!**********************************************************************
!
  timestr = d_zero
  tdif = idate2 - idate1
  timeend = tohours(tdif) * secph

  t_run_start = mpi_wtime()
  call RCM_run(timestr, timeend)
  t_run_end = mpi_wtime()
  ! comm_walltime accumulates across both init and run phases (unlike the
  ! I/O timers, which are split by phase), so it is reduced once here at
  ! the very end rather than also at the init/run boundary -- reducing it
  ! early would collapse it to a single cross-rank max before run-phase
  ! communication had even been added, corrupting the running total.
  ! Each rank's values are copied first, since the reductions themselves add
  ! to comm_walltime. Elements 2-5 are parts of element 1.
  comm_loc(1) = comm_walltime
  comm_loc(3) = gather_walltime
  comm_loc(4) = clm_gather_walltime
  comm_loc(5) = clm_read_walltime
  do icomm = 1, 5
    call minall(comm_loc(icomm),comm_min(icomm))
    call sumall(comm_loc(icomm),comm_sum(icomm))
    call maxall(comm_loc(icomm),comm_max(icomm))
  end do
  ! sav_io_read/write_walltime (mod_savefile.F90) accumulate across both init
  ! and run phases the same way comm_walltime does (a restart read happens in
  ! RCM_initialize, a save write in RCM_run) and are reduced once here for
  ! the same reason: reducing at the init/run boundary would collapse them
  ! to a cross-rank max before any run-phase SAV write had been added.
  call maxall(sav_io_read_walltime,sav_io_max)
  sav_io_read_walltime = sav_io_max
  call maxall(sav_io_write_walltime,sav_io_max)
  sav_io_write_walltime = sav_io_max
  if ( bench_myid == 0 ) then
    write(stdout,'(a,f14.3)') 'RUN_WALLTIME=', t_run_end - t_run_start
    write(stdout,'(a,f14.3)') 'RUN_IO_READ_WALLTIME=', run_io_read_walltime
    write(stdout,'(a,f14.3)') 'RUN_IO_WRITE_WALLTIME=', run_io_write_walltime
    ! Maximum, minimum and mean over ranks, and rank 0 (the I/O rank).
    do icomm = 1, 5
      write(stdout,'(a,f14.3)') trim(comm_name(icomm))//'_WALLTIME=', &
        comm_max(icomm)
      write(stdout,'(a,f14.3)') trim(comm_name(icomm))//'_WALLTIME_MIN=', &
        comm_min(icomm)
      write(stdout,'(a,f14.3)') trim(comm_name(icomm))//'_WALLTIME_MEAN=', &
        comm_sum(icomm)/real(nproc,rk8)
      write(stdout,'(a,f14.3)') trim(comm_name(icomm))//'_WALLTIME_RANK0=', &
        comm_loc(icomm)
    end do
    write(stdout,'(a,f14.3)') 'SAV_IO_READ_WALLTIME=', sav_io_read_walltime
    write(stdout,'(a,f14.3)') 'SAV_IO_WRITE_WALLTIME=', sav_io_write_walltime
  end if
!
!**********************************************************************
!
! Model Finalize
!
!**********************************************************************
!
  call RCM_finalize()
  !
  ! I/O timers added 2026-12-03 (see mod_iotimers in Share/mod_async_netcdf.F90).
  ! RCM_finalize has joined the async writer thread, so its counters are
  ! final. Each is the time inside nf90_put_var/nf90_get_var only, summed
  ! over threads on a rank, then the maximum over ranks.
  !
  io_sum(1) = io_tag_worker_walltime(io_tag_out_init) + &
              io_tag_main_walltime(io_tag_out_init)
  io_sum(2) = io_tag_worker_walltime(io_tag_out_run) + &
              io_tag_main_walltime(io_tag_out_run)
  io_sum(3) = io_tag_worker_walltime(io_tag_icbc_init) + &
              async_main_init_io_read_walltime
  io_sum(4) = io_tag_worker_walltime(io_tag_icbc_run) + &
              async_main_run_io_read_walltime
  io_sum(5) = io_tag_worker_walltime(io_tag_clm_hist) + &
              io_tag_main_walltime(io_tag_clm_hist)
  io_sum(6) = domain_io_read_walltime
  io_sum(7) = aux_init_io_read_walltime(io_aux_clm)
  io_sum(8) = aux_run_io_read_walltime(io_aux_clm)
  io_sum(9) = aux_init_io_read_walltime(io_aux_radclim)
  io_sum(10) = aux_run_io_read_walltime(io_aux_radclim)
  do iotimer = 1, 10
    call maxall(io_sum(iotimer),io_max10(iotimer))
  end do
  if ( bench_myid == 0 ) then
#ifdef ASYNC_NETCDF
    write(stdout,'(a,f14.3)') 'ASYNC_INIT_IO_WRITE_WALLTIME=', io_max10(1)
    write(stdout,'(a,f14.3)') 'ASYNC_RUN_IO_WRITE_WALLTIME=', io_max10(2)
    write(stdout,'(a,f14.3)') 'ASYNC_INIT_IO_READ_WALLTIME=', io_max10(3)
    write(stdout,'(a,f14.3)') 'ASYNC_RUN_IO_READ_WALLTIME=', io_max10(4)
#endif
    write(stdout,'(a,f14.3)') 'CLM_HIST_IO_WRITE_WALLTIME=', io_max10(5)
    write(stdout,'(a,f14.3)') 'DOMAIN_IO_READ_WALLTIME=', io_max10(6)
    write(stdout,'(a,f14.3)') 'CLM_INIT_IO_READ_WALLTIME=', io_max10(7)
    write(stdout,'(a,f14.3)') 'CLM_RUN_IO_READ_WALLTIME=', io_max10(8)
    write(stdout,'(a,f14.3)') 'RADCLIM_INIT_IO_READ_WALLTIME=', io_max10(9)
    write(stdout,'(a,f14.3)') 'RADCLIM_RUN_IO_READ_WALLTIME=', io_max10(10)
  end if
#ifndef OASIS
  call mpi_finalize(ierr)
#else
  !
  ! OASIS Finalization
  !
  call oasisxregcm_finalize
#endif
!
end program regcm
! vim: tabstop=8 expandtab shiftwidth=2 softtabstop=2
