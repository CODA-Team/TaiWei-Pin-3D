# tier_options.tcl
# Common to Innovus and OpenROAD. Resolve the net class before touching
# the database. A tier mask permits that die's local nets plus mixed nets.
# Physical visibility and inactive cell locks are managed separately.

proc _normalize_allow_net_class {raw_class} {
  set key [string tolower [string trim $raw_class]]
  switch -- $key {
    "" -
    "all" -
    "none" -
    "off" -
    "disabled" {
      return "all"
    }
    "upper" -
    "upper-only" -
    "upper_only" {
      return "upper_only"
    }
    "bottom" -
    "bottom-only" -
    "bottom_only" {
      return "bottom_only"
    }
    default {
      error "Unknown allow_net '$raw_class'. Use active / upper-only / bottom-only / all."
    }
  }
}

proc _format_allow_net_class {allow_net} {
  switch -- $allow_net {
    "upper_only" { return "upper-only" }
    "bottom_only" { return "bottom-only" }
    default { return "all" }
  }
}

proc _pin3d_flow_switch_mode {env_name default_mode} {
  set raw_value $default_mode
  if {[info exists ::env($env_name)] && $::env($env_name) ne ""} {
    set raw_value $::env($env_name)
  }
  set key [string tolower [string trim $raw_value]]
  switch -- $key {
    "" -
    "1" -
    "on" -
    "true" -
    "yes" -
    "enabled" {
      return "on"
    }
    "0" -
    "off" -
    "false" -
    "no" -
    "disabled" {
      return "off"
    }
    default {
      error "Unknown ${env_name} value '$raw_value'. Use on/off."
    }
  }
}

proc pin3d_allow_net_flow_mode {} {
  return [_pin3d_flow_switch_mode "PIN3D_ALLOW_NET_FLOW" "on"]
}

proc pin3d_allow_net_flow_enabled {} {
  expr {[pin3d_allow_net_flow_mode] eq "on"}
}

# Resolve the requested class once, before applying any policy. "active"
# always follows the current physical tier, including in hybrid runs.
proc pin3d_requested_allow_net {tier} {
  if {$tier ni {upper bottom}} { error "Invalid placement tier $tier" }
  set raw [string tolower [string trim [_get TIER_ALLOW_NET [_get ALLOW_NET active]]]]
  if {$raw in {"" active}} { return "${tier}_only" }
  return [_normalize_allow_net_class $raw]
}

proc pin3d_resolve_allow_net {tier} {
  set requested [pin3d_requested_allow_net $tier]
  set mode [pin3d_allow_net_flow_mode]
  set effective [expr {$mode eq "off" ? "all" : $requested}]
  if {$effective ne "all" && $effective ne "${tier}_only"} {
    puts "WARNING(PIN3D): Active tier $tier cannot optimize its local nets with TIER_ALLOW_NET=[_format_allow_net_class $effective]"
  }
  puts "INFO(PIN3D): active=$tier PIN3D_ALLOW_NET_FLOW=$mode requested_allow_net=[_format_allow_net_class $requested] effective_allow_net=[_format_allow_net_class $effective]"
  return $effective
}
