# shellcheck shell=sh
# Shared by /etc/init.d/fan-bpir4 and /usr/libexec/fan-bpir4-set (sourced).
#
# Devices are found by sysfs name/type, never by hwmon/trip index: those
# numbers change with the kernel, extra Wi-Fi cards, NVMe/SATA sensors, etc.

SYSFS=/sys
FAN_UCI=fan-bpir4

# Cooling levels (state 1..3 -> PWM) of the stock BPI-R4 device tree.
FAN_PWM_LOW=80
FAN_PWM_MED=128
FAN_PWM_HIGH=255
FAN_PWM_UNKNOWN=128   # used when the trip points cannot be identified

FAN_DEF_MODE=auto
FAN_DEF_PWM=128
FAN_DEF_LOW=40
FAN_DEF_MED=85
FAN_DEF_HIGH=115

fan_log() { logger -t fan-bpir4 "$*"; }

# fan_dec VALUE: strip leading zeros ("08" is octal inside $(( )))
fan_dec() {
	local v="$1"
	while [ ${#v} -gt 1 ] && [ "${v#0}" != "$v" ]; do v="${v#0}"; done
	echo "$v"
}

# fan_is_int VALUE MIN MAX
fan_is_int() {
	case "$1" in ''|*[!0-9]*) return 1;; esac
	[ ${#1} -le 4 ] || return 1
	local v
	v=$(fan_dec "$1")
	[ "$v" -ge "$2" ] && [ "$v" -le "$3" ]
}

# Each check prints a short message and returns 1 when the value is bad.
fan_check_mode() {
	case "$1" in auto|manual) return 0;; esac
	echo "mode must be auto or manual"; return 1
}
fan_check_pwm() {
	fan_is_int "$1" 0 255 && return 0
	echo "pwm must be 0..255"; return 1
}
fan_check_thr() { # LOW MED HIGH
	fan_is_int "$1" 10 80  || { echo "low threshold must be 10..80"; return 1; }
	fan_is_int "$2" 20 100 || { echo "medium threshold must be 20..100"; return 1; }
	fan_is_int "$3" 30 120 || { echo "high threshold must be 30..120"; return 1; }
	local l m h
	l=$(fan_dec "$1"); m=$(fan_dec "$2"); h=$(fan_dec "$3")
	[ "$l" -lt "$m" ] && [ "$m" -lt "$h" ] && return 0
	echo "thresholds must satisfy low < medium < high"; return 1
}
# fan_validate MODE PWM LOW MED HIGH
fan_validate() {
	fan_check_mode "$1" && fan_check_pwm "$2" && fan_check_thr "$3" "$4" "$5"
}

# --- discovery ---------------------------------------------------------------

# fan_find_hwmon NAME -> prints /sys/class/hwmon/hwmonN whose "name" is NAME
fan_find_hwmon() {
	local d
	for d in "$SYSFS"/class/hwmon/hwmon*; do
		[ -r "$d/name" ] || continue
		[ "$(cat "$d/name" 2>/dev/null)" = "$1" ] && { echo "$d"; return 0; }
	done
	return 1
}

# CPU thermal zone: type cpu-thermal / cpu_thermal, else thermal_zone0
fan_find_zone() {
	local z
	for z in "$SYSFS"/class/thermal/thermal_zone*; do
		[ -r "$z/type" ] || continue
		case "$(cat "$z/type" 2>/dev/null)" in
			cpu-thermal|cpu_thermal) echo "$z"; return 0;;
		esac
	done
	[ -d "$SYSFS/class/thermal/thermal_zone0" ] && { echo "$SYSFS/class/thermal/thermal_zone0"; return 0; }
	return 1
}

# Needs FAN_ZONE. The three "active" trips, coolest first, are the low / medium
# / high fan thresholds. Sets FAN_TRIP_LOW/MED/HIGH (…_temp files) or returns 1
# when there are not exactly three.
fan_find_trips() {
	FAN_TRIP_LOW=; FAN_TRIP_MED=; FAN_TRIP_HIGH=
	[ -n "$FAN_ZONE" ] || return 1
	local t b sorted
	sorted=$(for t in "$FAN_ZONE"/trip_point_*_type; do
		[ -r "$t" ] || continue
		[ "$(cat "$t" 2>/dev/null)" = active ] || continue
		b=${t%_type}
		echo "$(cat "${b}_temp" 2>/dev/null) ${b}_temp"
	done | sort -n)
	set -- $sorted
	[ $# -eq 6 ] || return 1
	case "$1$3$5" in *[!0-9]*|'') return 1;; esac
	FAN_TRIP_LOW=$2; FAN_TRIP_MED=$4; FAN_TRIP_HIGH=$6
	return 0
}

fan_detect() {
	FAN_PWM_HW=$(fan_find_hwmon pwmfan) || FAN_PWM_HW=
	FAN_ZONE=$(fan_find_zone) || FAN_ZONE=
}

# --- UCI ----------------------------------------------------------------------

# Sets FAN_MODE FAN_PWM FAN_T_LOW FAN_T_MED FAN_T_HIGH; bad values fall back
# to the defaults (each one separately) and are logged.
fan_load_uci() {
	. /lib/functions.sh
	FAN_U_MODE=; FAN_U_PWM=; FAN_U_LOW=; FAN_U_MED=; FAN_U_HIGH=
	_fan_read() {
		config_get FAN_U_MODE "$1" mode
		config_get FAN_U_PWM  "$1" pwm
		config_get FAN_U_LOW  "$1" temp_low
		config_get FAN_U_MED  "$1" temp_med
		config_get FAN_U_HIGH "$1" temp_high
	}
	config_load "$FAN_UCI"
	config_foreach _fan_read "$FAN_UCI"

	local msg
	FAN_MODE=$FAN_DEF_MODE
	if [ -n "$FAN_U_MODE" ]; then
		if msg=$(fan_check_mode "$FAN_U_MODE"); then FAN_MODE=$FAN_U_MODE
		else fan_log "config: $msg, using $FAN_DEF_MODE"; fi
	fi
	FAN_PWM=$FAN_DEF_PWM
	if [ -n "$FAN_U_PWM" ]; then
		if msg=$(fan_check_pwm "$FAN_U_PWM"); then FAN_PWM=$(fan_dec "$FAN_U_PWM")
		else fan_log "config: $msg, using $FAN_DEF_PWM"; fi
	fi
	FAN_T_LOW=$FAN_DEF_LOW; FAN_T_MED=$FAN_DEF_MED; FAN_T_HIGH=$FAN_DEF_HIGH
	if [ -n "$FAN_U_LOW$FAN_U_MED$FAN_U_HIGH" ]; then
		if msg=$(fan_check_thr "$FAN_U_LOW" "$FAN_U_MED" "$FAN_U_HIGH"); then
			FAN_T_LOW=$(fan_dec "$FAN_U_LOW"); FAN_T_MED=$(fan_dec "$FAN_U_MED"); FAN_T_HIGH=$(fan_dec "$FAN_U_HIGH")
		else
			fan_log "config: $msg, using $FAN_DEF_LOW/$FAN_DEF_MED/$FAN_DEF_HIGH"
		fi
	fi
}

# --- apply --------------------------------------------------------------------

# fan_write VALUE FILE
fan_write() {
	{ echo "$1" > "$2"; } 2>/dev/null && return 0
	fan_log "cannot write '$1' to $2"
	return 1
}

# fan_apply MODE PWM LOW MED HIGH  (values must already be validated)
# Returns 1 and sets FAN_ERR when the fan cannot be driven; sets FAN_WARN for
# non-fatal problems.
fan_apply() {
	local mode="$1" pwm="$2" low="$3" med="$4" high="$5" rc=0
	FAN_ERR=; FAN_WARN=
	fan_detect
	if [ -z "$FAN_PWM_HW" ]; then
		FAN_ERR="pwmfan hwmon device not found (is kmod-hwmon-pwmfan loaded?)"
		fan_log "$FAN_ERR"; return 1
	fi
	if [ -z "$FAN_ZONE" ]; then
		FAN_ERR="CPU thermal zone not found"
		fan_log "$FAN_ERR"; return 1
	fi

	if [ "$mode" = manual ]; then
		fan_write user_space "$FAN_ZONE/policy" || rc=1
		fan_write 1 "$FAN_PWM_HW/pwm1_enable" || rc=1
		fan_write "$pwm" "$FAN_PWM_HW/pwm1" || rc=1
		[ $rc -eq 0 ] || FAN_ERR="could not write to the fan or thermal zone (see logread -e fan-bpir4)"
		return $rc
	fi

	# auto: freeze the fan, set the trip temperatures, prime the PWM for the
	# current temperature, then give the zone back to step_wise. The zone is
	# interrupt driven (polling_delay=0), so step_wise would not re-evaluate on
	# its own and a stale low PWM could keep the fan stopped on a hot SoC.
	fan_write user_space "$FAN_ZONE/policy" || rc=1
	local init="$FAN_PWM_UNKNOWN"
	if fan_find_trips; then
		fan_write $((high * 1000)) "$FAN_TRIP_HIGH" || FAN_WARN="trip points are not writable, kernel defaults stay in effect"
		fan_write $((med  * 1000)) "$FAN_TRIP_MED"  || FAN_WARN="trip points are not writable, kernel defaults stay in effect"
		fan_write $((low  * 1000)) "$FAN_TRIP_LOW"  || FAN_WARN="trip points are not writable, kernel defaults stay in effect"
		# prime from what the kernel really has now
		local cur th tm tl
		cur=$(cat "$FAN_ZONE/temp" 2>/dev/null)
		th=$(cat "$FAN_TRIP_HIGH" 2>/dev/null); tm=$(cat "$FAN_TRIP_MED" 2>/dev/null); tl=$(cat "$FAN_TRIP_LOW" 2>/dev/null)
		case "$cur$th$tm$tl" in
			''|*[!0-9]*) ;;
			*)
				if   [ "$cur" -ge "$th" ]; then init=$FAN_PWM_HIGH
				elif [ "$cur" -ge "$tm" ]; then init=$FAN_PWM_MED
				elif [ "$cur" -ge "$tl" ]; then init=$FAN_PWM_LOW
				else init=0; fi;;
		esac
	else
		FAN_WARN="could not identify the three active trip points, thresholds not applied"
		fan_log "$FAN_WARN"
	fi
	fan_write 1 "$FAN_PWM_HW/pwm1_enable" || rc=1
	fan_write "$init" "$FAN_PWM_HW/pwm1" || rc=1
	fan_write step_wise "$FAN_ZONE/policy" || rc=1
	[ $rc -eq 0 ] || FAN_ERR="could not write to the fan or thermal zone (see logread -e fan-bpir4)"
	return $rc
}
