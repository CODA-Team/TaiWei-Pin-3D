# Both engines supply endpoint tiers, including the physical layers of IO pins.
# Count a signal/clock net once iff both tiers are present. HB via geometry is
# deliberately outside this classifier. Same-tier IO is diagnostic only.
namespace eval ::tier_metrics {}

proc ::tier_metrics::category {upper bottom io unknown} {
  if {$upper && $bottom} {
    return [expr {$io ? "Upper_Bottom_IO" : "Upper_Bottom"}]
  }
  if {$unknown} { return Unknown_Tier }
  if {$upper && $io} { return Upper_IO }
  if {$bottom && $io} { return Bottom_IO }
  return ""
}

proc ::tier_metrics::stats {array_name} {
  upvar 1 $array_name counts
  set crossings [expr {$counts(Upper_Bottom) + $counts(Upper_Bottom_IO)}]
  return [dict create \
    cross_tier_all $crossings \
    inter_tier_nets $crossings \
    same_tier_io_nets [expr {$counts(Upper_IO) + $counts(Bottom_IO)}] \
    upper_bottom $counts(Upper_Bottom) upper_bottom_io $counts(Upper_Bottom_IO) \
    upper_io $counts(Upper_IO) bottom_io $counts(Bottom_IO) unknown $counts(Unknown_Tier)]
}

proc ::tier_metrics::summary_lines {stats} {
  set lines [list "" "Total Cross-Tier Nets: [dict get $stats cross_tier_all]" \
    "Same-Tier IO Nets: [dict get $stats same_tier_io_nets]" "Category Totals:"]
  foreach key {Upper_Bottom Upper_Bottom_IO Upper_IO Bottom_IO Unknown_Tier} {
    set field [expr {$key eq "Unknown_Tier" ? "unknown" : [string tolower $key]}]
    lappend lines [format "  %-18s %d" $key [dict get $stats $field]]
  }
  return $lines
}

proc ::tier_metrics::hb_layer {} {
  if {[info exists ::env(HB_CUT_LAYER)] && $::env(HB_CUT_LAYER) ne ""} {
    return $::env(HB_CUT_LAYER)
  }
  return hb_layer
}
