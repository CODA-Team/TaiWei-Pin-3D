# One shared queue for the ordered UB or BB sweep. Every process keeps
# its own database loaded. Only worker zero publishes the winning mapping.

# Each worker scans the same ordered list once. Exclusive creation makes
# the first unclaimed point its next job, even when solve times differ.
proc partition_claim_point {queue tag} {
  if {$queue eq ""} { return 1 }
  try {
    set fh [open [file join $queue $tag] {WRONLY CREAT EXCL}]
  } trap {POSIX EEXIST} {} {
    return 0
  }
  close $fh
  return 1
}

# The caller supplies the point variable and a body returning the scores
# for that point. Child processes stop here, before selection and export.
proc partition_run_queue {script plan rank var points solve} {
  upvar 1 $var point
  set jobs [dict get $plan jobs]
  set threads [dict get $plan threads_per_job]
  set workers {}
  set scores {}
  set queue ""
  if {$rank != 0} {
    set queue $::env(PIN3D_PAR_QUEUE)
  } elseif {$jobs > 1} {
    set queue [exec mktemp -d [file join $::env(LOG_DIR) tritonpart.XXXXXXXX]]
  }

  try {
    try {
      if {$rank == 0} {
        for {set id 1} {$id < $jobs} {incr id} {
          set log [file join $::env(LOG_DIR) "2_tritonpart.[pid].worker$id.log"]
          set cmd [list env PIN3D_PAR_RANK=$id PIN3D_PAR_QUEUE=$queue \
            [info nameofexecutable] -no_init -threads $threads -exit $script]
          puts "INFO: TritonPart worker=$id log=$log"
          set channel [open [list | {*}$cmd > $log 2>@1] w]
          dict set workers $channel [list $id $log]
        }
      }

      foreach point $points {
        set tag [dict get $point tag]
        if {![partition_claim_point $queue $tag]} { continue }
        puts "INFO: TritonPart worker=$rank claimed=$tag"
        dict set scores $tag [uplevel 1 $solve]
      }
      if {$rank != 0} {
        partition_write [file join $queue worker$rank.scores] $scores
        exit
      }
    } finally {
      # Wait for all workers even on failure. A failed sweep cannot publish.
      set failed {}
      dict for {channel meta} $workers {
        lassign $meta id log
        if {[catch {close $channel} why]} {
          lappend failed "$log ($why)"
        } elseif {![file isfile [file join $queue worker$id.scores]]} {
          lappend failed "$log (missing scores)"
        }
      }
    }
    if {[llength $failed]} { error "TritonPart worker failed. See [join $failed {, }]" }
    dict for {channel meta} $workers {
      lassign $meta id log
      set fh [open [file join $queue worker$id.scores] r]
      try { set batch [read $fh] } finally { close $fh }
      dict for {tag candidates} $batch {
        if {[dict exists $scores $tag]} { error "Duplicate results for $tag" }
        dict set scores $tag $candidates
      }
    }
  } finally {
    if {$rank == 0 && $queue ne ""} { file delete -force -- $queue }
  }
  return $scores
}

# Always rank in plan order. A faster worker gets more work, not priority
# when two points tie. Only the dedicated experiment can repeat a point.
proc partition_select_winner {trials points mode budget {per_point 1}} {
  set best {}
  foreach point $points {
    set tag [dict get $point tag]
    if {![dict exists $trials $tag] || [llength [dict get $trials $tag]] != $per_point} {
      error "Expected $per_point candidate(s) for $tag"
    }
    foreach candidate [dict get $trials $tag] {
      if {[dict exists $candidate cut_counts]} {
        partition_log_candidate $candidate $budget
      } else {
        puts [format {INFO %s: STAT balance=%.6f seed=%d cut=%d target=%d tol=%d feasible=%s abs_diff=%d} \
          [_ts] [dict get $candidate ub] [dict get $candidate seed] [dict get $candidate cut] [dict get $budget target] \
          [dict get $budget tol] [dict get $candidate feasible] [dict get $candidate abs_diff]]
      }
      if {[candidate_better $candidate $best $mode]} { set best $candidate }
    }
  }
  return $best
}
