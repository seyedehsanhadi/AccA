#!/system/bin/sh

# AMPS - Adaptive Multi-device Probe & Selector.
V=7.3.16
#SQ#
# Motorola's MMI MediaTek driver exposes CURRENT_MAX as a write-only disable flag.
# Other MediaTek drivers expose a numeric current limit at the same supply names.
# Require both the vendor and the unreadable ABI before using boolean semantics.
mtk_current_flag() {
  case "/$1" in
    */mtk-master-charger/current_max|*/mtk-slave-charger/current_max|*/mtk-mst-div-chg/current_max|*/mtk-slv-div-chg/current_max) ;;
    *) return 1;;
  esac
  [ -f "$1" ] || return 1
  case "$(getprop ro.product.manufacturer 2>/dev/null)" in
    [Mm][Oo][Tt][Oo][Rr][Oo][Ll][Aa]*) ;;
    *) return 1;;
  esac
  ! cat "$1" >/dev/null 2>&1
}

mtk_current_flags() {
  local _mtk_name
  for _mtk_name in mtk-master-charger mtk-slave-charger mtk-mst-div-chg mtk-slv-div-chg; do
    mtk_current_flag "${1:-/sys/class/power_supply}/$_mtk_name/current_max" \
      && printf '%s\n' "${1:-/sys/class/power_supply}/$_mtk_name/current_max"
  done
  return 0
}

# Command nodes are not restoreable settings. Only re-detect a proven dead,
# low-voltage USB supply; an unknown reading must not destroy a working contract.
charge_redetect_safe() {
  local _p=${1:-/sys/class/power_supply} _f _v _i=
  [ ! -f /dev/.vr25/acc/.hvcontract ] || return 1
  [ ! -f /data/adb/vr25/acc-data/.rekick-off ] || return 1
  [ "$(cat "$_p/usb/present" 2>/dev/null)" = 1 ] ||
    [ "$(cat "$_p/usb/online" 2>/dev/null)" = 1 ] || return 1
  for _f in real_type usb_type type; do
    _v=$(cat "$_p/usb/$_f" 2>/dev/null)
    case $_v in *\[*\]*) _v=${_v#*\[}; _v=${_v%%\]*};; esac
    case $_v in *HVDCP*|*PD*|*QC*|*PPS*|*VOOC*|*WARP*|*DASH*|*SCP*|*hvdcp*|*pd*) return 1;; esac
  done
  _v=$(cat "$_p/usb/voltage_now" 2>/dev/null)
  case $_v in ''|*[!0-9]*) return 1;; esac
  [ "$_v" -gt 100000 ] && _v=$((_v / 1000))
  [ "$_v" -gt 0 ] && [ "$_v" -lt 5500 ] || return 1
  # Recovery needs positive evidence of a draining pack, not merely a zero
  # input sensor. Use the caller's calibrated reader, never a raw sign guess.
  if command -v _se_pack_flow >/dev/null 2>&1; then
    [ "$(_se_pack_flow)" = drain ] || return 1
  elif command -v classify_state >/dev/null 2>&1 && command -v med_cur >/dev/null 2>&1; then
    [ "${BLINDV:-0}" = 0 ] || return 1
    [ "$(classify_state 1 1 "$(med_cur)" "${POLARITY:-unknown}" 30000)" = DRAIN ] || return 1
    case "$(read_st)" in Discharging|"Not charging") :;; *) return 1;; esac
  else return 1; fi
  for _f in input_current_now current_now; do
    _i=$(cat "$_p/usb/$_f" 2>/dev/null); _i=${_i#-}
    case $_i in ''|*[!0-9]*) continue;; esac
    # Zero is scale-independent. Nonzero readings require calibrated units.
    if [ "$_i" != 0 ]; then
      if command -v rd_ma >/dev/null 2>&1; then _i=$(rd_ma "$_p/usb/$_f") || continue
      elif command -v _se_input_ma >/dev/null 2>&1; then
        _se_input_ma "$_i" "usb/$_f"; _i=$_sema
        [ "$_i" != null ] || continue
      else continue; fi
    fi
    [ "${_i#-}" -le 50 ] && return 0
    return 1
  done
  return 1
}
#/SQ#
export LC_ALL=C LANG=C
case "${1:-}" in --selftest|--version) _STONLY=1;; esac
_AMPSID="$( { sha256sum "$0" 2>/dev/null || sha1sum "$0" 2>/dev/null || md5sum "$0" 2>/dev/null; } | cut -c1-8 )"
case "$_AMPSID" in ''|*[!0-9a-f]*) _AMPSID=;; esac
SUPER=1; UNKNOWN=0
case "$*" in *--unknown*) UNKNOWN=1; SUPER=1;; esac
MODE=quick
case "$*" in *--complete*|*--all*|*--deep*) MODE=complete;; *--quick*|*--fast*) MODE=quick;; esac
WANT_UNPLUG=0; case "$*" in *--unplug*|*--accurate*) WANT_UNPLUG=1;; esac
[ "$WANT_UNPLUG" = 1 ] && MODE=complete
[ "${UNKNOWN:-0}" = 1 ] && MODE=complete

_uid="$(id -u 2>/dev/null)"
if [ "${_STONLY:-}" != 1 ] && [ -n "$_uid" ] && [ "$_uid" != 0 ] && [ -z "${ACC_REEXEC:-}" ]; then
  _ampsq=
  for _a in "$@"; do
    _ampsq="$_ampsq '$(printf '%s' "$_a" | sed "s/'/'\\''/g")'"
  done
  for _su in su tsu sudo; do command -v "$_su" >/dev/null 2>&1 && { echo "[*] AMPS: elevating to root via $_su ..."; exec "$_su" -c "ACC_REEXEC=1 sh '$0'$_ampsq"; }; done
  echo "!! AMPS needs root. Grant root in your root manager, then run:  su -c 'sh $0'"; exit 1
fi

PSY="${PSY:-/sys/class/power_supply}"
if [ -n "${TMPD:-}" ]; then :
elif [ "${_STONLY:-}" = 1 ]; then TMPD=/data/local/tmp
else
  for _t in /data/local/tmp "${TMPDIR:-}" "$HOME/.acc-compat" "$HOME" /tmp; do
    [ -n "$_t" ] || continue; mkdir -p "$_t" 2>/dev/null
    [ -d "$_t" ] && ( : > "$_t/.acc_wt" ) 2>/dev/null && { rm -f "$_t/.acc_wt" 2>/dev/null; TMPD="$_t"; break; }
  done
  [ -n "${TMPD:-}" ] || TMPD=/data/local/tmp
fi
BK="${BK:-$TMPD/acc_compat_bk}"
STOPF="/data/local/tmp/.acc-compat-stop"
ART="/data/local/tmp/acc-compat-verified"
AMPSD="${AMPSD:-/data/adb/vr25/acc-data}"
BLF="${BLF:-$AMPSD/.acc-compat-blacklist}"
JRN="${JRN:-$AMPSD/.acc-compat-inflight}"
RCT="${RCT:-$AMPSD/.acc-compat-recent}"
LYR="${LYR:-$AMPSD/.acc-compat-layer}"
DLY="${DLY:-$AMPSD/.acc-compat-danger}"
RDM="${RDM:-$AMPSD/.acc-compat-reading}"
DRD="${DRD:-$AMPSD/.acc-compat-readdeny}"
# Safety
bootid(){ cat /proc/sys/kernel/random/boot_id 2>/dev/null || echo unknown; }
PBL="${PBL:-$AMPSD/.probe-blacklist}"
_BLTAB=$(printf '\t'); _BLCR=$(printf '\r')
SNAP="$BK/snap.tsv"; DISC="$BK/disc.txt"; SNLIST="$BK/snlist"
SCHG="$BK/s_chg.tsv"; SUNP="$BK/s_unplug.tsv"; SHELD="$BK/s_held.tsv"; GENC="$BK/gen.tsv"
POLL=3; SETTLE=4; TO=5; MAXSEC=1020; MAX_NEW=20; MAX_CURR=10; MAX_GEN=12
DID=0; RESTORED=0; ACTIVE=1; SKIPALL=0; WARN=
BYPASS=; BYPASS_HELD=; LONGOK=; CUT=; DRAIN=; THROTTLE=; NOTHELD=; LEVELOK=; REASSERT=; WORKING=; NEWHITS=; GENHITS=; SUPERHITS=; ADDLINES=
STABMAP=; LEAKY=; STAB=
RESUMES=; STUCKS=; CFG_BYPASS=; CFG_CUT=; CFG_DRAIN=; CFG_LEVEL=; LVL_DRAIN=
ENGDUMPED=0; OBS_UNPLUG=0; OBS_ENGAGE=0; EXTRA_DIRS=""
CUR_USABLE=1; CUR_FROZEN=0; BLINDV=0; V0=0; VNOISE=0; VDROP=25; VRISE=0; CTYPE0=; PROOF=current
BL_WHY=; BL_ONLINE=1; BL_CT=; BL_VLAST=0
TEACH_P=; TEACH_ON=; TEACH_OFF=; LEARNED=; BUILT=; MAX_TEACH=12; TEACHED=0; NLEARN=0; TBUILT=0
DISC_CAP=120
[ "${MODE:-quick}" = complete ] && { MAXSEC=1800; MAX_NEW=40; MAX_GEN=24; MAX_TEACH=24; MAX_CURR=16; DISC_CAP=300; }
OBSERVED_ONLY=; obs_n=0; GATE_FAILS=0; ACC_SW_NOW=; ACC_IDLE=; ACC_DRAIN=; ACC_IDLE1=; ACC_DRAIN1=; ACC_FALLBACK=; INCONC=
TRUST_RE='charging_enabled|battery_charging_enabled|charge_enabled|charging_enable|charge_enable|enable_charging|enable_charger|input_suspend|battery_input_suspend|op_disable_charge|disable_charging|charge_disable|disable_charger|batt_slate_mode|slate_mode|mmi_charging_enable|smart_charging_interruption|night_charging|bypass_charger|charger_bypass|charging_suspend_en|charger_limit_en|charger_control|force_charger_suspend|force_usb_suspend|charge_pause|charge_control_limit|restrict_chg|StartCharging_Test|StopCharging_Test|charging_call_state|slowly_charging|battery_charging_state'
SHELD2="$BK/s_held2.tsv"; TEACHC="$BK/teach.tsv"
EFFECT_RE='^(status|charge_type|charging_speed|current_now|current_avg|current_max|input_current_now|input_current_limited|voltage_now|voltage_avg|voltage_ocv|capacity|capacity_raw|temp|batt_temp|online|present|health|charge_counter|charge_full|charge_full_design|charge_now|time_to_full_now|time_to_empty_now|cycle_count|power_now|energy_now|resistance|soc|msoc|rsoc)$'
REARM_RE='current_max|constant_charge_current|input_current'
[ "${_STONLY:-}" = 1 ] || mkdir -p "$BK" 2>/dev/null

[ -n "${SRCDIR:-}" ] || case "$0" in */*) SRCDIR="${0%/*}";; esac
pick_outdir(){
  local d
  for d in \
    /sdcard/Download /storage/emulated/0/Download /data/media/0/Download \
    "${EXTERNAL_STORAGE:-}/Download" "$HOME/storage/downloads" "$HOME/storage/shared/Download" \
    /sdcard/Documents /sdcard /storage/emulated/0 /storage/self/primary \
    "${SRCDIR:-}" "$HOME" "$TMPD"; do
    [ -n "$d" ] && [ -d "$d" ] || continue
    if ( : > "$d/.acc_wtest" ) 2>/dev/null; then rm -f "$d/.acc_wtest" 2>/dev/null; printf '%s' "$d"; return; fi
  done
  printf '%s' "$TMPD"
}
if [ "${_STONLY:-}" != 1 ]; then
SRCDIR="${SRCDIR%/}"
OUTDIR="$(pick_outdir)"
TS="$(date +%Y%m%d-%H%M%S 2>/dev/null | tr -cd '0-9-')"
[ -n "$TS" ] || TS="$(cat /proc/uptime 2>/dev/null | cut -d. -f1 | tr -cd '0-9')"
[ -n "$TS" ] || TS=report
OUTBASE="acc-compat-report-$TS.txt"
OUT="$OUTDIR/$OUTBASE"
n=1; while [ -e "$OUT" ]; do OUTBASE="acc-compat-report-$TS-$n.txt"; OUT="$OUTDIR/$OUTBASE"; n=$((n+1)); done
OUT2="$TMPD/$OUTBASE"
true > "$OUT" 2>/dev/null; true > "$OUT2" 2>/dev/null; true > "$SNAP" 2>/dev/null; true > "$BK/wr-accepted" 2>/dev/null; true > "$BK/wr-refused" 2>/dev/null; true > "$DISC" 2>/dev/null; true > "$SNLIST" 2>/dev/null
true > "$SCHG" 2>/dev/null; true > "$SUNP" 2>/dev/null; true > "$SHELD" 2>/dev/null; true > "$GENC" 2>/dev/null; true > "$BK/tested" 2>/dev/null
true > "$BK/graded" 2>/dev/null
true > "$BK/dead" 2>/dev/null; true > "$BK/stab" 2>/dev/null
REG="$BK/switches.tsv"; true > "$REG" 2>/dev/null
true > "$BK/combo.tsv" 2>/dev/null; true > "$BK/combo_seen" 2>/dev/null
true > "$SHELD2" 2>/dev/null; true > "$TEACHC" 2>/dev/null; true > "$BK/teach_combo.tsv" 2>/dev/null
fi

log(){ case "$*" in '==== LAYER '*) _lm="${1#==== LAYER }"; lyr_mark "${_lm%% *}";; esac
  case "$*" in '==== '*) _ln="$(san "$(now)")"; set -- "[t+$(( _ln - ${START:-_ln} ))s d+$(( _ln - ${_TL:-_ln} ))s] $*"; _TL="$_ln";; esac; printf '%s\n' "$*"; printf '%s\n' "$*" >> "$OUT" 2>/dev/null; [ "$OUT" = "$OUT2" ] || printf '%s\n' "$*" >> "$OUT2" 2>/dev/null; }
canon(){ case "$1" in
    /sdcard/*) [ -d /storage/emulated/0 ] && printf '/storage/emulated/0/%s' "${1#/sdcard/}" || printf '%s' "$1";;
    /sdcard) [ -d /storage/emulated/0 ] && printf '/storage/emulated/0' || printf '%s' "$1";;
    *) printf '%s' "$1";; esac; }
friendly(){ case "$1" in
    /sdcard/*) printf 'Internal phone storage > %s' "$(printf '%s' "${1#/sdcard/}" | tr '/' '>')";;
    /storage/emulated/0/*) printf 'Internal phone storage > %s' "$(printf '%s' "${1#/storage/emulated/0/}" | tr '/' '>')";;
    /storage/self/primary/*) printf 'Internal phone storage > %s' "$(printf '%s' "${1#/storage/self/primary/}" | tr '/' '>')";;
    /sdcard|/storage/emulated/0|/storage/self/primary) printf 'Internal phone storage';;
    /data/local/tmp*) printf 'a hidden system folder -- use the COPY-TEXT method below instead';;
    *) printf '%s' "$1";; esac; }
warn(){ WARN="$WARN
  - $*"; log "  ! $*"; }
# Busybox before 1.30 wants `timeout -t SECS`. There `timeout 5 cat node` runs a program named 5, so every
# read came back empty and every write failed: SuperSU SM-G935V scans found no switch and never saw an unplug.
HAVE_TO=0
if timeout 1 true >/dev/null 2>&1; then HAVE_TO=1
elif timeout -t 1 true >/dev/null 2>&1; then HAVE_TO=1; timeout(){ _tos=$1; shift; command timeout -t "$_tos" "$@"; }
fi
command -v awk >/dev/null 2>&1 || printf '%s\n' "! awk not found on this device -- the observe/diff discovery layers (S2/6c/6d) will find nothing; known-switch layers still run." >&2
acc_to(){ if [ "$HAVE_TO" = 1 ]; then timeout 15 "$@"; else "$@"; fi; }
rd(){ if [ "$HAVE_TO" = 1 ]; then timeout "$TO" cat "$1" 2>/dev/null; else cat "$1" 2>/dev/null; fi; }
rd1(){ if [ "$HAVE_TO" = 1 ]; then timeout 1 cat "$1" 2>/dev/null; else cat "$1" 2>/dev/null; fi; }
ex(){ [ -e "$1" ]; }
boot_abnormal(){
  case "$(getprop sys.boot.reason 2>/dev/null) $(getprop ro.boot.bootreason 2>/dev/null)" in
    *panic*|*watchdog*|*wdog*|*kernel_panic*|*hang_detect*|*hang*|*wdt*|*WDT*|*HWT*) return 0;;
  esac
  return 1; }
lyr_mark(){
  [ -n "${1:-}" ] || return 0
  LSKIP=0; lyr_danger "$1" && LSKIP=1
  mkdir -p "$AMPSD" 2>/dev/null || :
  printf '%s\t%s\n' "$1" "$(bootid)" > "$LYR" 2>/dev/null || :
  sync 2>/dev/null || :; }
lyr_skip(){
  [ "${LSKIP:-0}" = 1 ] || return 1
  [ -n "${_LSKW:-}" ] && return 0
  _LSKW=1
  log "  [skipped] this phone restarted abnormally while an earlier scan was inside this layer."
  log "            Allow it again with:  --blacklist rm layer:${1:-?}"
  return 0; }
lyr_skippable(){
  case "${1:-}" in S1|6|6f) return 0;; esac
  return 1
}
lyr_danger(){
  [ -n "${1:-}" ] || return 1
  [ -s "$DLY" ] 2>/dev/null || return 1
  while IFS="$_BLTAB" read -r _dl _drest || [ -n "${_dl:-}" ]; do
    _dl=${_dl%"$_BLCR"}
    [ "$_dl" = "$1" ] && return 0
  done < "$DLY"
  return 1; }
rdd_has(){
  [ -n "${1:-}" ] || return 1
  [ -s "$DRD" ] 2>/dev/null || return 1
  while IFS="$_BLTAB" read -r _rdl _rdrest || [ -n "${_rdl:-}" ]; do
    _rdl=${_rdl%"$_BLCR"}
    [ "$_rdl" = "$1" ] && return 0
  done < "$DRD"
  return 1; }
jrn_begin(){ [ -n "${1:-}" ] || return 0
  mkdir -p "$AMPSD" 2>/dev/null || :
  { printf '%s\n' "$1"; printf '%s\n' "${2-}"; rd "$1" 2>/dev/null | sed -n 1p; } > "$JRN" 2>/dev/null || :
  sync 2>/dev/null || :
  [ -s "$JRN" ]; }
jrn_end(){
  [ -z "${1:-}" ] || { printf '%s\t%s\t%s\n' "$1" "${2-}" "$(bootid)" > "$RCT" 2>/dev/null || :; sync 2>/dev/null || :; }
  rm -f "$JRN" 2>/dev/null || :; }
bl_in(){
  [ -s "$2" ] || return 1
  while IFS="$3" read -r _bll _blrest || [ -n "${_bll:-}" ]; do
    _bll=${_bll%"$_BLCR"}
    case "$_bll" in ''|'#'*) continue;; esac
    [ "$_bll" = "$1" ] || [ "$_bll" = "$_BLFP" ] || [ "$_bll" = "$_BLBN" ] || continue
    return 0
  done < "$2"
  return 1; }
bl_has(){
  [ -n "${1:-}" ] || return 1
  _BLBN=${1##*/power_supply/}; _BLFP=/sys/class/power_supply/$_BLBN
  bl_in "$1" "$BLF" "$_BLTAB" && return 0
  bl_in "$1" "$PBL" ' ' && return 0
  return 1; }
bl_add(){ [ -n "${1:-}" ] || return 0; bl_has "$1" && return 0
  mkdir -p "$AMPSD" 2>/dev/null || :
  printf '%s\t%s\t%s\n' "$1" "${2-}" "$(date '+%Y-%m-%d %H:%M' 2>/dev/null)" >> "$BLF" 2>/dev/null || :
  sync 2>/dev/null || :; }
survivor_check(){
  if [ -s "$RDM" ] 2>/dev/null; then
    _rdd=$(cut -f1 "$RDM" 2>/dev/null); _rdb=$(cut -f2 "$RDM" 2>/dev/null)
    rm -f "$RDM" 2>/dev/null || :
    if [ -n "$_rdd" ] && [ -n "$_rdb" ] && [ "$_rdb" != unknown ] && [ "$_rdb" != "$(bootid)" ]; then
      mkdir -p "$AMPSD" 2>/dev/null || :
      rdd_has "$_rdd" || printf '%s\t%s\n' "$_rdd" "$(date '+%Y-%m-%d %H:%M' 2>/dev/null)" >> "$DRD" 2>/dev/null || :
      rm -f "$RCT" "$LYR" 2>/dev/null || :
      sync 2>/dev/null || :
      log ""
      log "  !! Your phone restarted while an earlier scan was only READING the charger folder"
      log "  !!   $_rdd"
      log "  !! Nothing was being written, so no switch is blamed or blacklisted."
      log "  !! The scan's node snapshots will leave that folder out on this phone. To allow it again:"
      log "  !!   --blacklist rm read:$_rdd"
      log ""
    fi
  fi
  if [ -s "$RCT" ] 2>/dev/null; then
    _rcn=$(cut -f1 "$RCT" 2>/dev/null); _rcv=$(cut -f2 "$RCT" 2>/dev/null); _rcb=$(cut -f3 "$RCT" 2>/dev/null)
    if [ -n "$_rcb" ] && [ "$_rcb" != unknown ] && [ "$_rcb" = "$(bootid)" ]; then
      _rcn=
    else
      rm -f "$RCT" 2>/dev/null || :
      _rcabn=0; boot_abnormal && _rcabn=1
      [ "$_rcabn" = 1 ] || _rcn=
    fi
    case "$_rcn" in
      /*) case "$_rcn" in
            *" "*|*"	"*) : ;;
            *) if [ -n "$_rcb" ] && [ "$_rcb" != unknown ] && [ "$_rcb" != "$(bootid)" ]; then
                 bl_add "$_rcn" "$_rcv"
                 # This branch blacklists and restores NOTHING - there is no journal here, only
                 # the value that was written. For a node whose release value is known that is
                 # enough, and leaving a Motorola disable flag latched strands the phone exactly
                 # as the journal branch did.
                 command -v mtk_current_flag >/dev/null 2>&1 && mtk_current_flag "$_rcn"                    && { chmod u+w "$_rcn" 2>/dev/null
                        printf '0
' > "$_rcn" 2>/dev/null || :
                        mkdir -p "$AMPSD/logs" 2>/dev/null || :
                        echo "$(date '+%m-%d %H:%M' 2>/dev/null) restored $_rcn <- 0 (reboot after write)"                           >> "$AMPSD/logs/amps-restore.log" 2>/dev/null || :; }
                 log ""
                 log "  !! Your phone restarted shortly AFTER a scan wrote:"
                 log "  !!   $_rcn${_rcv:+  (value: $_rcv)}"
                 log "  !! The write itself returned, so this was not caught while it happened;"
                 log "  !! it is blacklisted because the scan never reached its own exit."
                 log "  !! If the restart was unrelated, allow it again with:"
                 log "  !!   --blacklist rm $_rcn"
                 log ""
               fi;;
          esac;;
    esac
  fi
  if [ -s "$LYR" ] 2>/dev/null; then
    _lyn=$(cut -f1 "$LYR" 2>/dev/null); _lyb=$(cut -f2 "$LYR" 2>/dev/null)
    rm -f "$LYR" 2>/dev/null || :
    if [ -n "$_lyn" ] && [ -n "$_lyb" ] && [ "$_lyb" != unknown ] && [ "$_lyb" != "$(bootid)" ] \
       && boot_abnormal && ! lyr_danger "$_lyn"
    then
      log ""
      log "  !! Your phone restarted abnormally while an earlier scan was inside LAYER $_lyn,"
      log "  !! and nothing had been written at the time -- so there is no single node to blame."
      if lyr_skippable "$_lyn"; then
        mkdir -p "$AMPSD" 2>/dev/null || :
        printf '%s\t%s\n' "$_lyn" "$(date '+%Y-%m-%d %H:%M' 2>/dev/null)" >> "$DLY" 2>/dev/null || :
        sync 2>/dev/null || :
        log "  !! That layer will be SKIPPED from now on so the same thing cannot happen again."
        log "  !! To allow it again:  --blacklist rm layer:$_lyn"
      else
        log "  !! LAYER $_lyn cannot be skipped automatically -- only the read-heavy discovery"
        log "  !! layers can. If it happens again, please send this report; it names the layer,"
        log "  !! which is what we need to make it skippable."
      fi
      log ""
    fi
  fi
  [ -s "$JRN" ] 2>/dev/null || return 0
  _svn="$(sed -n 1p "$JRN" 2>/dev/null)"
  _svval="$(sed -n 2p "$JRN" 2>/dev/null)"
  _svold="$(sed -n 3p "$JRN" 2>/dev/null)"
  rm -f "$JRN" 2>/dev/null || :
  case "$_svn" in
    /*) : ;;
    *) return 0 ;;
  esac
  case "$_svn" in
    *" "*|*"	"*) return 0 ;;
  esac
  bl_add "$_svn" "$_svval"
  # Motorola's MMI current_max has no getter, so jrn_begin could only record an EMPTY old value
  # and the restore below was skipped - leaving the disable flag latched and the phone unable to
  # charge, with nothing left to undo it. Device-proven on a moto g64 5G: a two-line
  # .acc-compat-inflight naming mtk-mst-div-chg/current_max. Its release value is known (0).
  [ -n "$_svold" ] || { command -v mtk_current_flag >/dev/null 2>&1     && mtk_current_flag "$_svn" && _svold=0; }
  [ -n "$_svold" ] && [ -e "$_svn" ] && { chmod u+w "$_svn" 2>/dev/null
    printf '%s\n' "$_svold" > "$_svn" 2>/dev/null || :
    mkdir -p "$AMPSD/logs" 2>/dev/null || :
    echo "$(date '+%m-%d %H:%M' 2>/dev/null) restored $_svn <- $_svold (interrupted scan)"       >> "$AMPSD/logs/amps-restore.log" 2>/dev/null || :; }
  log ""
  log "  !! The previous scan did not return: your phone went down while writing"
  log "  !!   $_svn${_svval:+  (it went down writing: $_svval)}"
  log "  !! It has been restored to '${_svold:-unknown}' and PERMANENTLY blacklisted on this phone."
  log "  !! It will never be written again. Remove it from the list with:"
  log "  !!   --blacklist rm <node>      (see the list: --blacklist)"
  log ""
}
kernel_owned_probe(){
  case "$1" in
    */charge_control_limit)
      case "$(rd "${1}_max")" in [1-9]|10) return 0;; esac;;
    */main/constant_charge_current_max)
      # SMB5 exposes the effective hardware register here, not the owning vote.
      # Replaying a throttled reading pins the register below the live FCC vote.
      [ -f /sys/kernel/debug/pmic-votable/FCC_MAIN/status ] &&
        [ -f "${1%/main/*}/battery/constant_charge_current_max" ] && return 0;;
  esac
  return 1
}
wr(){ ex "$1" || return 1
  kernel_owned_probe "$1" && return 1
  case "$1" in */apsd_rerun|*/rerun_aicl)
    # A rejected baseline attempt stays rejected for this scan, including restore.
    # Keyed by the whole path: usb/apsd_rerun and qcom-battery/apsd_rerun are different nodes.
    _rk=$BK/redetect-$(printf '%s' "$1" | tr / _)
    [ ! -e "$_rk" ] || return 1
    true > "$_rk" || return 1
    charge_redetect_safe "$PSY" || return 1
  ;; esac
  if mtk_current_flag "$1"; then
    case "$2" in 0|1) :;; *) return 1;; esac
  fi
  if [ "${_RESTORING:-0}" != 1 ] && bl_has "$1"; then
    case "|${_BLSAID:-}|" in
      *"|$1|"*) : ;;
      *) _BLSAID="${_BLSAID:-}|$1"
         [ -n "${_BLREFUSED:-}" ] || { _BLREFUSED=1
           log "  [blocked] refusing to write blacklisted nodes (see --blacklist)"; }
         log "  [blocked] $1 -- on the blocked list, not written (silenced for the rest of this run)" ;;
    esac
    return 1
  fi
  # Recovery and finalist writes share the same first-write snapshot as probes.
  snap_add "$1" || { log "  [snapshot-refused] $1: original unavailable or not durably saved; not written"; return 1; }
  chmod u+w "$1" 2>/dev/null
  { [ "${_RESTORING:-0}" = 1 ] || jrn_begin "$1" "$2"; } || {
    [ -n "${_JRNWARNED:-}" ] || { _JRNWARNED=1
      warn "cannot write the crash journal (/data full or read-only?) -- skipping ALL node writes this run. Nothing is changed. Free some space and re-run."; }
    return 1; }
  if [ "$HAVE_TO" = 1 ]; then printf '%s\n' "$2" | timeout "$TO" tee "$1" >/dev/null 2>&1
  else { printf '%s\n' "$2" > "$1"; } 2>/dev/null; fi
  _wrc=$?
  jrn_end "$1" "$2"
  if [ "$_wrc" = 0 ]; then printf '%s\n' "$1" >> "$BK/wr-accepted"; else printf '%s\t%s\n' "$1" "$2" >> "$BK/wr-refused"; fi 2>/dev/null
  return $_wrc
}
fw_moved(){
  grep -qxF "$1" "$BK/wr-accepted" 2>/dev/null && return 1
  grep -qxF "$1	$2" "$BK/wr-refused" 2>/dev/null && return 1
  cut -f1 "$BK/wr-refused" 2>/dev/null | grep -qxF "$1"
}
[ "${_STONLY:-}" = 1 ] || survivor_check 2>/dev/null || :

case "${1:-}" in --blacklist)
  shift
  case "${1:-list}" in
    list|'')
      if [ -s "$BLF" ]; then
        echo "Nodes blacklisted on this phone (AMPS will never write these):"
        while IFS= read -r _bline || [ -n "${_bline:-}" ]; do
          case "$_bline" in ''|'#'*) continue;; esac
          _bl=${_bline%%"$_BLTAB"*}; _brest=${_bline#*"$_BLTAB"}
          [ "$_brest" = "$_bline" ] && _brest=
          _bv=${_brest%%"$_BLTAB"*}; _bw=${_brest#*"$_BLTAB"}
          [ "$_bw" = "$_brest" ] && _bw=
          echo "  $_bl${_bv:+   (went down writing: $_bv)}${_bw:+   [$_bw]}"
        done < "$BLF"
        echo ""
      else
        echo "Blacklist is empty. Nothing has crashed this phone during a scan."
      fi
      if [ -s "$PBL" ]; then
        echo "Also blocked by ACC's own probe blacklist:"
        while IFS=' ' read -r _bl _brest || [ -n "${_bl:-}" ]; do
          case "$_bl" in ''|'#'*) continue;; esac; echo "  $_bl"
        done < "$PBL"
        echo ""
      fi
      if [ -s "$DLY" ]; then
        echo "Scan layers skipped on this phone (it restarted abnormally inside them):"
        while IFS= read -r _dline || [ -n "${_dline:-}" ]; do
          case "$_dline" in ''|'#'*) continue;; esac
          _dl=${_dline%%"$_BLTAB"*}; _dw=${_dline#*"$_BLTAB"}; [ "$_dw" = "$_dline" ] && _dw=
          echo "  layer:$_dl${_dw:+   [$_dw]}"
        done < "$DLY"
        echo ""
      fi
      if [ -s "$DRD" ]; then
        echo "Charger folders not read on this phone (it restarted while a scan read them):"
        while IFS= read -r _dline || [ -n "${_dline:-}" ]; do
          case "$_dline" in ''|'#'*) continue;; esac
          _dl=${_dline%%"$_BLTAB"*}; _dw=${_dline#*"$_BLTAB"}; [ "$_dw" = "$_dline" ] && _dw=
          echo "  read:$_dl${_dw:+   [$_dw]}"
        done < "$DRD"
        echo ""
      fi
      echo "Remove one:  --blacklist rm <node>      Remove all:  --blacklist clear"
      echo "A layer:     --blacklist rm layer:<name>"
      echo "A folder:    --blacklist rm read:<folder>";;
    add)
      [ -n "${2:-}" ] || { echo "usage: --blacklist add <full/sysfs/path>"; exit 2; }
      bl_add "$2"
      if bl_has "$2"; then echo "added: $2"; else
        echo "could not add: $2" >&2
        echo "The list at $BLF could not be written (read-only or full /data?)." >&2
        exit 1
      fi;;
    rm|remove|del)
      [ -n "${2:-}" ] || { echo "usage: --blacklist rm <full/sysfs/path>   |   --blacklist rm layer:<name>"; exit 2; }
      case "$2" in
        layer:*)
          _rml=${2#layer:}; _rmgot=0
          if [ -s "$DLY" ]; then
            true > "$DLY.tmp" 2>/dev/null || :
            while IFS= read -r _dline || [ -n "${_dline:-}" ]; do
              _df=${_dline%%"$_BLTAB"*}; _df=${_df%"$_BLCR"}
              [ "$_df" = "$_rml" ] && { _rmgot=1; continue; }
              printf '%s\n' "$_dline" >> "$DLY.tmp" 2>/dev/null || :
            done < "$DLY"
            if [ -s "$DLY.tmp" ]; then mv -f "$DLY.tmp" "$DLY" 2>/dev/null || :
            else rm -f "$DLY.tmp" "$DLY" 2>/dev/null || :; fi
            sync 2>/dev/null || :
          fi
          if [ "$_rmgot" = 1 ] && lyr_danger "$_rml"; then
            echo "could not remove: layer $_rml" >&2
            echo "The list at $DLY could not be rewritten (read-only or full /data?)." >&2
            exit 1
          fi
          [ "$_rmgot" = 1 ] && echo "layer $_rml will be scanned again" || echo "not skipped: layer $_rml"
          exit 0;;
        read:*)
          _rml=${2#read:}; _rmgot=0
          if [ -s "$DRD" ]; then
            true > "$DRD.tmp" 2>/dev/null || :
            while IFS= read -r _dline || [ -n "${_dline:-}" ]; do
              _df=${_dline%%"$_BLTAB"*}; _df=${_df%"$_BLCR"}
              [ "$_df" = "$_rml" ] && { _rmgot=1; continue; }
              printf '%s\n' "$_dline" >> "$DRD.tmp" 2>/dev/null || :
            done < "$DRD"
            if [ -s "$DRD.tmp" ]; then mv -f "$DRD.tmp" "$DRD" 2>/dev/null || :
            else rm -f "$DRD.tmp" "$DRD" 2>/dev/null || :; fi
            sync 2>/dev/null || :
          fi
          if [ "$_rmgot" = 1 ] && rdd_has "$_rml"; then
            echo "could not remove: read:$_rml" >&2
            echo "The list at $DRD could not be rewritten (read-only or full /data?)." >&2
            exit 1
          fi
          [ "$_rmgot" = 1 ] && echo "folder $_rml will be read again" || echo "not skipped: folder $_rml"
          exit 0;;
      esac
      rm -f "$AMPSD/.bl-released-${2##*/}" 2>/dev/null || :
      _rmn=${2##*/power_supply/}; _rmfp=/sys/class/power_supply/$_rmn; _rmgot=0
      if [ -s "$BLF" ]; then
        true > "$BLF.tmp" 2>/dev/null || :
        while IFS= read -r _rml || [ -n "${_rml:-}" ]; do
          _rmf=${_rml%%"$_BLTAB"*}; _rmf=${_rmf%"$_BLCR"}
          if [ "$_rmf" = "$2" ] || [ "$_rmf" = "$_rmfp" ] || [ "$_rmf" = "$_rmn" ]; then _rmgot=1; continue; fi
          printf '%s\n' "$_rml" >> "$BLF.tmp" 2>/dev/null || :
        done < "$BLF"
        if [ "$_rmgot" = 1 ]; then
          if [ -s "$BLF.tmp" ]; then mv -f "$BLF.tmp" "$BLF" 2>/dev/null || :
          else rm -f "$BLF.tmp" "$BLF" 2>/dev/null || :; fi
          sync 2>/dev/null || :
        else rm -f "$BLF.tmp" 2>/dev/null || :; fi
      fi
      if [ "$_rmgot" = 1 ]; then
        if bl_has "$2"; then
          echo "could not remove: $2" >&2
          echo "The list at $BLF could not be rewritten (read-only or full /data?)." >&2
          exit 1
        fi
        echo "removed: $2"
        echo "WARNING: this node crashed your phone before. It can now be tested again."
      else
        _BLBN=$_rmn; _BLFP=$_rmfp
        if bl_in "$2" "$PBL" ' '; then
          true > "$PBL.tmp" 2>/dev/null || :
          while IFS= read -r _rml || [ -n "${_rml:-}" ]; do
            _rmf=${_rml%% *}; _rmf=${_rmf%"$_BLCR"}
            if [ "$_rmf" = "$2" ] || [ "$_rmf" = "$_rmfp" ] || [ "$_rmf" = "$_rmn" ] \
              || [ "${_rmf##*/power_supply/}" = "$_rmn" ]; then continue; fi
            printf '%s\n' "$_rml" >> "$PBL.tmp" 2>/dev/null || :
          done < "$PBL"
          mv -f "$PBL.tmp" "$PBL" 2>/dev/null || rm -f "$PBL.tmp" 2>/dev/null
          sync 2>/dev/null || :
          if bl_in "$2" "$PBL" ' '; then
            echo "could not remove: $2" >&2
            echo "The list at $PBL could not be rewritten (read-only or full /data?)." >&2
            exit 1
          fi
          echo "removed: $2"
          echo "WARNING: this node crashed your phone before. It can now be tested again."
          exit 0
        fi
        echo "not blacklisted: $2"
      fi;;
    clear)
      rm -f "$BLF" "$DLY" "$DRD" "$AMPSD"/.bl-released-* 2>/dev/null || :
      [ -e "$PBL" ] && { true > "$PBL" 2>/dev/null || :; }
      sync 2>/dev/null || :
      if [ -s "$BLF" ] || [ -s "$PBL" ] || [ -s "$DLY" ] || [ -s "$DRD" ]; then
        echo "could not clear the blocked list (read-only or full /data?)." >&2
        exit 1
      fi
      echo "Blacklist cleared. All entries removed."
      echo "WARNING: any node that previously crashed this phone can now be tested again.";;
    *) echo "usage: --blacklist [list|add <node>|rm <node>|clear]"; exit 2;;
  esac
  exit 0;;
esac
# Measurements
read1(){ rd "$1" 2>/dev/null | sed -n '1p' | cut -d' ' -f1; }
pclean(){ LC_ALL=C tr -dc ' -~'; }
pclean2(){ LC_ALL=C tr -dc ' -~\n'; }
read_st(){ rd "$BATT/status" | sed -n '1p' | pclean; }
san(){ local v; _s="$1"; case "$_s" in +*) _s="${_s#+}";; esac; _sg=; case "$_s" in -*) _sg=-; _s="${_s#-}";; esac; case "$_s" in ''|*[!0-9]*) echo 0; return;; esac; while :; do case "$_s" in 0[0-9]*) _s="${_s#0}";; *) break;; esac; done; [ "$_s" = 0 ] && _sg=; echo "$_sg$_s"; }
abs(){ v="${1#-}"; case "$v" in ''|*[!0-9]*) echo 0;; *) echo "$v";; esac; }
sgn(){ case "$1" in -*) echo n;; *) echo p;; esac; }
is_charging(){ local c m; c="$1"; case "$c" in ''|*[!0-9-]*) echo 1; return;; esac
  m="${c#-}"; [ "$m" -gt "$THR" ] 2>/dev/null || { echo 0; return; }
  [ "$(sgn "$c")" = "$CHGDIR" ] && echo 1 || echo 0; }
is_idle(){ local bct bd bs bv m; case "$1" in unknown|'') echo 0; return;; esac; m="$(abs "$1")"; [ "$m" -le "$IDLE" ] 2>/dev/null && echo 1 || echo 0; }

_norm(){ case "$2" in
    inverted) case "$1" in -*) printf '%s\n' "${1#-}";; 0) echo 0;; *) printf '%s\n' "-$1";; esac;;
    *) printf '%s\n' "$1";; esac; }

learn_chgdir(){ case "$3" in 1) ;; *) echo "p low"; return;; esac
  case "$1" in
    Charging|charging) echo "$2 med";;
    Discharging|discharging|"Not charging"|"not charging")
      [ "$2" = p ] && echo "n med" || echo "p med";;
    *) echo "$2 med";; esac; }

node_unit(){
  local n v u peer pv
  n="$1"; u=
  if [ "$n" = "${CURF:-}" ]; then
    u="${AMPS_CURRENT_UNIT:-${CUR_UNIT:-}}"
  elif [ "$n" = "${CHGIN:-}" ]; then
    u="${AMPS_INPUT_UNIT:-${CHGIN_UNIT:-}}"
  fi
  case "$u" in '') :;; mA|uA|unknown) echo "$u"; return;; *) echo unknown; return;; esac
  v="$(abs "$(san "$(read1 "$n")")")"
  case "$n" in "$BATT/current_now"|"$BATT/current_avg")
    if [ "$v" -gt 0 ] && [ "$v" -lt 16000 ]; then
      # A second gauge reading the SAME current settles the unit: bms first, because it measures the
      # pack current and should land within a quarter of this node once both are in the same unit.
      for peer in "$PSY/bms/current_now" "$PSY/bms/current_avg"; do
        [ "$peer" = "$n" ] && continue
        pv="$(abs "$(san "$(read1 "$peer")")")"
        if [ "$pv" -ge 16000 ] && [ "$pv" -ge $((v * 750)) ] && [ "$pv" -le $((v * 1250)) ]; then echo mA; return; fi
      done
    fi
    if [ "$n" = "$BATT/current_now" ]; then
      case "${ST_UNIT:-}" in mA|uA) echo "$ST_UNIT"; return;; esac
    fi
    # Still nothing, and no bms to ask (OnePlus 8 Pro, kona, oplus). Any other MEASUREMENT node
    # settles it, but only at the same ~1000x ratio the bms rule uses: input and battery current
    # differ physically by at most about 3x, so a factor that close to 1000 is a unit difference and
    # nothing else. Ranked below ST_UNIT on purpose - a reported unit beats a ratio.
    if [ "$v" -gt 0 ] && [ "$v" -lt 16000 ]; then
      for peer in $PSY/*/current_now $PSY/*/current_avg $PSY/*/input_current_now; do
        [ "$peer" = "$n" ] && continue
        # -e inline, not ex(): node_unit is lifted by name into fixtures, and a reader that grows a
        # dependency they do not lift reports the product as broken. Same trap the _se_* helpers hit.
        [ -e "$peer" ] || continue
        pv="$(abs "$(san "$(read1 "$peer")")")"
        [ "$pv" -ge 16000 ] 2>/dev/null || continue
        if [ "$pv" -ge $((v * 750)) ] && [ "$pv" -le $((v * 1250)) ]; then echo mA; return; fi
      done
    fi;;
  esac
  [ "$v" -ge 16000 ] && { echo uA; return; }
  echo unknown
}
counter_value(){ local v; v="$(rd "$1")"; case "$v" in +*) v=${v#+};; esac; case "$v" in ''|*[!0-9]*) return 1;; esac; [ "${#v}" -le 32 ] || return 1; v="$(san "$v")"; [ "${#v}" -le 9 ] && [ "$v" -gt 0 ] || return 1; echo "$v"; }
rd_current(){ local r raw u suffix=; raw="$(rd "$1")"; case "$raw" in *' mA') suffix=mA; raw=${raw%' mA'};; *' uA') suffix=uA; raw=${raw%' uA'};; esac; r="$raw"; case "$r" in +*|-*) r="${r#?}";; esac; case "$r" in ''|*[!0-9]*) return 1;; esac; [ "${#r}" -le 32 ] || return 1; u="${2:-$(node_unit "$1")}"; [ -z "$suffix" ] || [ "$u" = "$suffix" ] || return 1; raw="$(san "$raw")"; r="${raw#-}"; case "$u" in mA) [ "${#r}" -le 6 ] && [ "$r" -le 100000 ] || return 1; echo $((raw * 1000));; uA) [ "${#r}" -le 9 ] && [ "$r" -le 100000000 ] || return 1; echo "$raw";; *) return 1;; esac; }
rd_ma(){ local c; c="$(rd_current "$@")" || return 1; echo $((c / 1000)); }
classify_state(){ local _raw="$3"; case "$_raw" in +*|-*) _raw=${_raw#?};; esac; case "$_raw" in ''|*[!0-9]*) echo UNKNOWN; return;; esac; case "$4" in normal|inverted) :;; *) echo UNKNOWN; return;; esac; _csc="$(_norm "$3" "$4")"; _csp=0; { [ "$1" = 1 ] || [ "$2" = 1 ]; } && _csp=1; _csm="${_csc#-}"
  if [ "$_csp" = 0 ]; then
    case "$_csc" in -*) echo DISCHARGING; return;; esac
    [ "${_csm:-0}" -gt "$5" ] 2>/dev/null && echo MISLABEL || echo STANDBY; return; fi
  if [ "${_csm:-0}" -le "$5" ] 2>/dev/null; then [ "$2" = 1 ] && echo BYPASS || echo CUT; return; fi
  case "$_csc" in
    -*) if [ "$2" = 1 ] && [ "${_csm:-0}" -gt "$5" ] 2>/dev/null; then echo DRAIN; else echo CUT; fi;;
    *)  if [ "${_csm:-0}" -gt "$5" ] 2>/dev/null; then echo CHARGING
        elif [ "$2" = 1 ]; then echo BYPASS; else echo CUT; fi;; esac; }

minimize_combo(){
  minimal=""
  while IFS="	" read -r p von voff; do
    over && { minimal="$minimal$p $von $voff "; continue; }
    wr "$p" "$von"
    sleep 6
    if [ "$(chg_now)" = 1 ]; then
      wr "$p" "$voff"; minimal="$minimal$p $von $voff "
      log "    $p : REQUIRED (re-enabling it resumed charging)"
      sleep 2
    else
      _mw=0
      while [ "$_mw" -lt 12 ] && [ "$(chg_now)" = 0 ]; do sleep 3; _mw=$((_mw+3)); done
      if [ "$(chg_now)" = 1 ]; then
        wr "$p" "$voff"; minimal="$minimal$p $von $voff "
        log "    $p : REQUIRED (charging resumed after ~$(( _mw + 6 ))s -- slow node, kept)"
        sleep 2
      else
        log "    $p : not needed (hold persisted through a $(( _mw + 6 ))s re-check)"
      fi
    fi
  done < "$1"
  [ -n "$minimal" ] || { minimal="$(awk -F'	' '{printf "%s %s %s ", $1, $2, $3}' "$1")"
    log "    (minimization inconclusive -- keeping the full set)"; }
}

level_flat(){ level_enf | while read -r _lf; do case "|$LVL_DRAIN|" in *"|$_lf|"*) ;; *) printf '%s\n' "$_lf";; esac; done; }
level_writable(){ printf '%s' "${LEVELOK:-}" | tr '|' '
' | sed '/^$/d' | grep -v '(ro)$'; }

level_enf(){ printf '%s' "${LEVELOK:-}" | tr '|' '
' | sed '/^$/d' | grep -v '(ro)$' | grep -v '(accepts)$'; }

classify_unheld(){
  _cuf="${1#-}"; case "$_cuf" in ''|*[!0-9]*) _cuf=0;; esac
  _cul="${2#-}"; case "$_cul" in ''|*[!0-9]*) _cul=0;; esac
  _cu3=0; case "$3" in Discharging|discharging|"Not charging"|"not charging") _cu3=1;; esac
  _cu4=0; case "$4" in Discharging|discharging|"Not charging"|"not charging") _cu4=1;; esac
  [ "$_cu3" = 1 ] && [ "$_cu4" = 1 ] && [ "$5" = 1 ] && { echo CUT; return; }
  [ "$8" = 1 ] && { echo NONE; return; }
  _cumax="$_cuf"; [ "$_cul" -gt "$_cumax" ] 2>/dev/null && _cumax="$_cul"
  _cumin="$_cuf"; [ "$_cul" -lt "$_cumin" ] 2>/dev/null && _cumin="$_cul"
  [ "$_cumax" -lt "$6" ] 2>/dev/null && [ "$_cumin" -gt "$7" ] 2>/dev/null && { echo THROTTLE; return; }
  echo NONE; }

lvl_pick(){ case "|$LVL_DRAIN|" in *"|$1|"*) [ -z "$2" ] || return 0;; esac; printf '%s' "$1"; }
drain_votes(){ _dv=0; for _ki in 1 2 3; do _kc="$(med_cur)"; { online_now && [ "$(sgn "$_kc")" != "$CHGDIR" ] && [ "$(abs "$_kc")" -gt "$IDLE" ]; } 2>/dev/null && _dv=$((_dv+1)); sleep 1; done; echo "$_dv"; }
reco_pick(){
  for _rp in "native-level:$1" "bypass:$2" "bypass:$4" "cut:$3" "drain:$5" "native-accepts:$6" "throttle:$7"; do
    _rpl="${_rp#*:}"
    [ -n "$_rpl" ] && { printf '%s|%s\n' "$_rpl" "${_rp%%:*}"; return 0; }
  done; }

_lblof(){ printf '%s' "$1" | cut -d'|' -f1; }
_clsof(){ printf '%s' "$1" | cut -d'|' -f2; }
# Finalist checks
fstress_verdict(){ _fov="${1:-0}"; _fn="${2:-0}"; _fcapd="${3:-0}"; _fcls="${4:-}"; _fchg="${5:-0}"; _fho="${6:-}"
  case "$_fov" in ''|*[!0-9]*) _fov=0;; esac
  case "$_fn" in ''|*[!0-9]*) _fn=0;; esac
  case "$_fcapd" in ''|*[!0-9-]*) _fcapd=0;; esac
  case "$_fchg" in ''|*[!0-9]*) _fchg=0;; esac
  [ "$_fcls" = native-level ] && { printf CLEAN; return; }
  { [ "$_fchg" -ge 3 ] 2>/dev/null && [ "$(( _fchg * 3 ))" -ge "$_fn" ] 2>/dev/null; } && { printf LEAK; return; }
  [ "$_fcapd" -gt 0 ] 2>/dev/null && { printf INCONCLUSIVE-CAPACITY; return; }
  { [ "$_fov" -ge 3 ] 2>/dev/null && [ "$(( _fov * 3 ))" -ge "$_fn" ] 2>/dev/null; } && [ "$_fho" != held ] && { printf REARM; return; }
  printf CLEAN; }
# Transition samples are not hold samples. Require two settled observations,
# then test sustained enforcement separately; missing evidence never means idle.
fstress_sample(){
  local current status temp
  FS_REASON=; FS_SAMPLE=unknown
  stop_check
  over && { FS_REASON=DEADLINE; return 1; }
  if [ -n "${TEMPF:-}" ]; then
    temp="$(batt_temp)"
    case "$temp" in ''|*[!0-9]*) FS_REASON=UNKNOWN-TEMPERATURE; return 1;; esac
    [ "$temp" -lt "${TMAX:-450}" ] || { FS_REASON=THERMAL; return 1; }
  fi
  status="$(read_st)"
  if [ "${BLINDV:-0}" = 1 ]; then
    case "$status" in Charging|Discharging|Full|"Not charging"|NotCharging) ;; *) FS_REASON=UNKNOWN-STATUS; return 1;; esac
    current=unavailable; FS_SAMPLE="$(bcharge)"
  else
    current="$(med_cur)"
    case "${current#-}" in ''|*[!0-9]*) FS_REASON=UNKNOWN-CURRENT; return 1;; esac
    FS_SAMPLE="$(is_charging "$current")"
  fi
  log "    stress-sample uptime=$(now) phase=$1 current_uA=$current status=$status charging=$FS_SAMPLE blind=${BLINDV:-0} confidence=${SIGN_CONF:-unknown}"
  case "$FS_SAMPLE" in 0|1) return 0;; *) FS_REASON=UNKNOWN-SAMPLE; return 1;; esac
}
fstress_wait(){
  local target phase elapsed stable budget
  target="$1"; phase="$2"; budget="${3:-20}"; elapsed=0; stable=0
  while [ "$elapsed" -lt "$budget" ]; do
    sleep 2; elapsed=$((elapsed+2))
    fstress_sample "$phase" || return 1
    if [ "$FS_SAMPLE" = "$target" ]; then stable=$((stable+1)); else stable=0; fi
    [ "$stable" -ge 2 ] && return 0
  done
  FS_REASON=NO-TRANSITION; return 1
}
fstress_hold(){
  local elapsed duration
  elapsed=0; duration="${1:-20}"
  [ "$duration" -ge 6 ] 2>/dev/null || duration=6
  while [ "$elapsed" -lt "$duration" ]; do
    sleep 2; elapsed=$((elapsed+2))
    fstress_sample passive-hold || return 1
    [ "$FS_SAMPLE" = 0 ] || { FS_REASON=LEAK; return 1; }
  done
}
fstress_thermal(){ case "${1:-}" in ''|*[!0-9]*) return 1;; esac
  [ "$1" -ge 1 ] 2>/dev/null && [ "$1" -le 10 ] 2>/dev/null; }
list_drop(){ printf '%s' "$1" | tr '|' '\n' | awk -v x="$2" 'NF && $0 != x {printf "|%s", $0}'; }
drop_finalist(){ _df_lbl="$1"; _df_cfg="$2"
  BYPASS="$(list_drop "$BYPASS" "$_df_lbl")"; BYPASS_HELD="$(list_drop "$BYPASS_HELD" "$_df_lbl")"
  CUT="$(list_drop "$CUT" "$_df_lbl")"; DRAIN="$(list_drop "$DRAIN" "$_df_lbl")"; THROTTLE="$(list_drop "$THROTTLE" "$_df_lbl")"
  LONGOK="$(list_drop "$LONGOK" "$_df_lbl")"
  [ "$CFG_BYPASS" = "$_df_cfg" ] && CFG_BYPASS=
  [ "$CFG_CUT" = "$_df_cfg" ] && CFG_CUT=
  [ "$CFG_DRAIN" = "$_df_cfg" ] && CFG_DRAIN=
  [ "$CFG_LEVEL" = "$_df_cfg" ] && CFG_LEVEL=
  if [ -s "$REG" ]; then
    awk -F'\t' -v l="$_df_lbl" -v c="$_df_cfg" '$4 != l && $2 != c' "$REG" > "$REG.tmp" && mv -f "$REG.tmp" "$REG"
  fi
  _df_path="$(printf '%s' "$_df_cfg" | awk '{print $1}')"
  if [ -n "$_df_path" ]; then
    ADDLINES="$(printf '%s\n' "$ADDLINES" | awk -v p="$_df_path " 'index($0,p)==0')"
    NEWHITS="$(printf '%s' "$NEWHITS" | tr '|' '\n' | awk -v p="$_df_path" 'NF && index($0,p)==0 {printf "|%s",$0}')"
    GENHITS="$(printf '%s' "$GENHITS" | tr '|' '\n' | awk -v p="$_df_path" 'NF && index($0,p)==0 {printf "|%s",$0}')"
    SUPERHITS="$(printf '%s' "$SUPERHITS" | tr '|' '\n' | awk -v p="$_df_path" 'NF && index($0,p)==0 {printf "|%s",$0}')"
    LEARNED="$(printf '%s' "$LEARNED" | tr '|' '\n' | awk -v p="$_df_path" 'NF && index($0,p)==0 {printf "|%s",$0}')"
    BUILT="$(printf '%s' "$BUILT" | tr '|' '\n' | awk -v p="$_df_path" 'NF && index($0,p)==0 {printf "|%s",$0}')"
  fi
  case "$WORKING" in "$_df_lbl ("*)
    WORKING=; _df_next="$(printf '%s' "$BYPASS" | tr '|' '\n' | sed '/^$/d' | sed -n '1p')"; [ -n "$_df_next" ] && WORKING="$_df_next (BYPASS)"
    [ -n "$WORKING" ] || { _df_next="$(printf '%s' "$CUT" | tr '|' '\n' | sed '/^$/d' | sed -n '1p')"; [ -n "$_df_next" ] && WORKING="$_df_next (CUT)"; }
    [ -n "$WORKING" ] || { _df_next="$(printf '%s' "$DRAIN" | tr '|' '\n' | sed '/^$/d' | sed -n '1p')"; [ -n "$_df_next" ] && WORKING="$_df_next (DRAIN)"; };;
  esac
}
native_stress(){
  local label cfg node on start orig sorig cap stop cycle verdict wait
  label="$1"; cfg="$2"; set -- $cfg; node="$1"; on="$2"; start=
  _FS_UNVERIFIED="$label"
  [ "${ACTIVE:-0}" = 1 ] && [ "${BLINDV:-1}" = 0 ] && [ "${CUR_USABLE:-0}" = 1 ] && ! over || {
    log "  $label: native cycle not measured (baseline/sensor/deadline); needs re-test."; return 0; }
  cap="$(san "$(read1 "$BATT/capacity")")"
  [ "$cap" -ge 15 ] && [ "$cap" -lt 85 ] && [ "${3:-}" = pcap ] || return 0
  case "$node" in
    */charge_stop_level) start="${node%/*}/charge_start_level";;
    */charge_control_end_threshold) start="${node%/*}/charge_control_start_threshold";;
  esac
  [ -n "$start" ] && [ -w "$start" ] || start=
  orig="$(read1 "$node")"; sorig=
  [ "$orig" -eq "$orig" ] 2>/dev/null && [ "$on" -eq "$on" ] 2>/dev/null || return 0
  if [ -n "$start" ]; then
    sorig="$(read1 "$start")"
    case "$sorig" in ''|*[!0-9]*) return 0;; esac
    [ "$on" -gt "$cap" ] 2>/dev/null || return 0
    snap_add "$start"
  fi
  snap_add "$node"; stop=$((cap-5)); cycle=0; verdict=CLEAN
  log "  $label: native paired pause/resume verification (current anchored)"
  while [ "$cycle" -lt "${STRESS_CYCLES:-2}" ]; do
    stop_check
    if over || [ "$(batt_temp)" -ge "${TMAX:-450}" ]; then verdict=INCONCLUSIVE; break; fi
    wr "$node" "$on"
    [ -z "$start" ] || wr "$start" "$((on-1))"
    wait=0
    while [ "$wait" -lt 30 ] && [ "$(chg_now)" != 1 ]; do sleep 2; wait=$((wait+2)); done
    [ "$(chg_now)" = 1 ] || { verdict=NO-BASELINE; break; }
    [ -z "$start" ] || wr "$start" "$((stop-8))"
    wr "$node" "$stop"
    [ "$(read1 "$node")" = "$stop" ] || { verdict=WRITE-REJECTED; break; }
    sleep "$SETTLE"; hold_probe
    [ "$(native_verdict "$SAMP_LAST" "$SAMP_N" "$BLINDV" 0)" = verified ] || { verdict=NO-PAUSE; break; }
    sleep 6; hold_probe
    [ "$(native_verdict "$SAMP_LAST" "$SAMP_N" "$BLINDV" 0)" = verified ] || { verdict=LEAK; break; }
    wr "$node" "$on"
    [ -z "$start" ] || wr "$start" "$((on-1))"
    wait=0
    while [ "$wait" -lt 30 ] && [ "$(chg_now)" != 1 ]; do sleep 2; wait=$((wait+2)); done
    [ "$(chg_now)" = 1 ] || { verdict=RESUME-FAIL; break; }
    cycle=$((cycle+1)); log "    native cycle $cycle: pause held; charging resumed after ~${wait}s"
  done
  # Bridge above the saved start before restoring the pair; stop must exceed start.
  [ -z "$start" ] || { wr "$node" "$on"; wr "$start" "$sorig"; }
  wr "$node" "$orig"
  [ "$(read1 "$node")" = "$orig" ] && { [ -z "$start" ] || [ "$(read1 "$start")" = "$sorig" ]; } || verdict=RESTORE-FAIL
  if [ "$verdict" = CLEAN ] && [ "$cycle" -gt 0 ]; then
    _FS_UNVERIFIED=; log "    -> CONFIRMED: native limit paused and resumed ${cycle}x."; return 0
  fi
  log "    -> native cycle $verdict: not confirmed this run."
  case "$verdict" in INCONCLUSIVE|NO-BASELINE|CLEAN) return 0;; esac
  drop_finalist "$label" "$cfg"
  LEVELOK="$(list_drop "$LEVELOK" "$label")"; le_enf=; LVL_BY_ACC=0
  return 1
}
finalist_stress(){
  local _fs_lbl _fs_cfg _fs_cls _fs_group _fs_nodes _fs_node _fs_primary _fs_ev _fs_orig
  local _fs_tmax _fs_v _fs_c0 _fs_c1 _fs_capd _fs_ov _fs_chg _fs_i _fs_changed _fs_ho _fs_w
  local _fs_cycle _fs_cycles _fs_hold _fs_wait _fs_cycle_bad _fs_resume_bad
  _fs_lbl="$1"; _fs_cfg="$2"; _fs_cls="${3:-}"
  _FS_UNVERIFIED="$_fs_lbl"
  [ -n "$_fs_lbl" ] && [ -n "$_fs_cfg" ] && [ "${STRESS_FINALIST:-1}" = 1 ] \
    && [ "${ACC_DEFER:-0}" = 0 ] && [ "$CAP" -ge 12 ] 2>/dev/null && [ "$CAP" -lt 96 ] 2>/dev/null && ! over || return 0
  set -- $_fs_cfg; _fs_primary="$1"; _fs_tmax=
  [ "$#" = 3 ] && [ "${_fs_primary##*/}" = charge_control_limit ] && _fs_tmax="$(read1 "${_fs_primary}_max")"
  if fstress_thermal "$_fs_tmax"; then
    _fs_v="THERMAL-LEVEL (${_fs_primary##*/}_max=$_fs_tmax: kernel thermal mitigation level, not a deterministic charging switch)"
    log ""; log "==== FINALIST STRESS-TEST (functional ownership gate) ===="; log "  $_fs_lbl: $_fs_v"
    log "    -> DISCARDED ($_fs_v): do NOT use it. Re-picking the next-best finalist."
    REASSERT="$REASSERT|$_fs_lbl"
    drop_finalist "$_fs_lbl" "$_fs_cfg"
    if [ "$_fs_lbl" = "$le_enf" ]; then LEVELOK="$(list_drop "$LEVELOK" "$le_enf")"; le_enf=; LVL_BY_ACC=0; fi
    return 1
  fi
  if [ "$_fs_cls" = native-level ]; then
    log ""
    log "==== FINALIST STRESS-TEST (native level limit: engage already measured) ===="
    if [ "${LVL_BY_ACC:-0}" = 1 ]; then
      log "  $_fs_lbl: native %-limit taken from ACC's own working configuration -- this run never saw it engage (the battery did not cross the limit while scanning), so there is nothing here to re-hammer. Not independently confirmed."
    else
      native_stress "$_fs_lbl" "$_fs_cfg"; return $?
    fi
    return 0
  fi
  _FS_UNVERIFIED="$_fs_lbl"
  case " ${_FS_SEEN:-} " in *" $_fs_lbl "*) return 0;; esac
  _FS_SEEN="${_FS_SEEN:-} $_fs_lbl"
  set -- $_fs_cfg
  _fs_group=0; [ "$#" -gt 3 ] && _fs_group=1
  _fs_primary="$1"
  _fs_nodes="$BK/fstress.tsv"; true > "$_fs_nodes" 2>/dev/null
  while [ "$#" -ge 3 ]; do
    _fs_node="$1"; _fs_ev="$3"
    case "$_fs_node" in /*) :;; *) _fs_node="$PSY/$_fs_node";; esac
    _fs_ev="$(printf '%s' "$_fs_ev" | sed 's/::/ /g')"
    [ -n "$_fs_ev" ] || return 0
    [ -n "$_fs_node" ] && [ -w "$_fs_node" ] || return 0
    _fs_orig="$(rd "$_fs_node" | sed -n '1p')"
    # This ABI has no getter; its known release value is zero. The current and
    # pause/resume checks below still have to prove that the flag controls charge.
    if command -v mtk_current_flag >/dev/null 2>&1 && mtk_current_flag "$_fs_node"; then _fs_orig=0; fi
    [ -n "$_fs_orig" ] || return 0
    snap_add "$_fs_node"
    printf '%s\t%s\t%s\n' "$_fs_node" "$_fs_ev" "$_fs_orig" >> "$_fs_nodes"
    shift 3
    [ "$_fs_group" = 1 ] || break
  done
  [ -s "$_fs_nodes" ] || return 0
  if [ "$_fs_group" = 0 ]; then
    case "$_fs_lbl" in *"${_fs_node##*/}"*) ;; *) return 0;; esac
  fi
  log ""
  log "==== FINALIST STRESS-TEST (settle, sustained hold, pause/resume) ===="
  recover_online 8 >/dev/null 2>&1
  if ! fstress_wait 1 baseline; then
    log "  $_fs_lbl: INCONCLUSIVE ($FS_REASON); no confirmed charging baseline, switch not written."
    return 0
  fi
  _fs_v=CLEAN
  while IFS="	" read -r _fs_node _fs_ev _fs_orig; do
    wr "$_fs_node" "$_fs_ev" || _fs_v=WRITE-FAILED
  done < "$_fs_nodes"
  if [ "$_fs_v" = CLEAN ] && ! fstress_wait 0 engage; then
    _fs_v="$FS_REASON"; [ "$_fs_v" = NO-TRANSITION ] && _fs_v=NO-PAUSE
  fi
  _fs_c0="$(san "$(read1 "$BATT/capacity")")"; _fs_ov=0; _fs_chg=0; _fs_i=0
  while [ "$_fs_v" = CLEAN ] && [ "$_fs_i" -lt "${STRESS_HITS:-12}" ]; do
    stop_check; _fs_changed=0
    while IFS="	" read -r _fs_node _fs_ev _fs_orig; do
      wr "$_fs_node" "$_fs_ev" || _fs_v=WRITE-FAILED
      if ! { command -v mtk_current_flag >/dev/null 2>&1 && mtk_current_flag "$_fs_node"; }; then
        [ "$(rd "$_fs_node" | sed -n '1p')" != "$_fs_ev" ] && _fs_changed=1
      fi
    done < "$_fs_nodes"
    [ "$_fs_changed" = 1 ] && _fs_ov=$(( _fs_ov + 1 ))
    [ "$_fs_v" = CLEAN ] || break
    # Some ABIs restart their asynchronous transition even on identical writes.
    if ! fstress_wait 0 reassert; then
      _fs_v="$FS_REASON"; [ "$_fs_v" = NO-TRANSITION ] && _fs_v=NO-PAUSE
      break
    fi
    [ "$FS_SAMPLE" = 1 ] && _fs_chg=$(( _fs_chg + 1 ))
    _fs_i=$(( _fs_i + 1 ))
  done
  # A switch that needs constant reassertion is not a sustained hold. Keep it
  # engaged without writes even when its getter agrees with the requested value.
  _fs_ho=
  if [ "$_fs_v" = CLEAN ]; then
    if fstress_hold "${STRESS_HANDSOFF:-20}"; then _fs_ho=held; else _fs_v="$FS_REASON"; fi
  fi
  _fs_c1="$(san "$(read1 "$BATT/capacity")")"; _fs_capd=$(( _fs_c1 - _fs_c0 ))
  if [ "$_fs_v" = CLEAN ]; then
    _fs_v="$(fstress_verdict "$_fs_ov" "$_fs_i" "$_fs_capd" "$_fs_cls" "$_fs_chg" "$_fs_ho")"
  fi
  log "  $_fs_lbl: settled samples=$_fs_i readback-mismatches=$_fs_ov charging=$_fs_chg passive=$_fs_ho capacity_delta=$_fs_capd -> $_fs_v"
  while IFS="	" read -r _fs_node _fs_ev _fs_orig; do
    wr "$_fs_node" "$_fs_orig" || _fs_v=RESTORE-FAILED
  done < "$_fs_nodes"
  _fs_cycle=0; _fs_resume_bad=0; _fs_cycles="${STRESS_CYCLES:-2}"
  if [ "$_fs_v" = CLEAN ] && ! fstress_wait 1 resume 90; then
    _fs_v="$FS_REASON"
    [ "$_fs_v" != NO-TRANSITION ] || { _fs_v=RESUME-FAIL; _fs_resume_bad=1; }
  fi
  while [ "$_fs_v" = CLEAN ] && [ "$_fs_cycle" -lt "$_fs_cycles" ]; do
    while IFS="	" read -r _fs_node _fs_ev _fs_orig; do
      wr "$_fs_node" "$_fs_ev" || _fs_v=WRITE-FAILED
    done < "$_fs_nodes"
    if [ "$_fs_v" = CLEAN ] && ! fstress_wait 0 cycle-engage; then
      _fs_v="$FS_REASON"; [ "$_fs_v" = NO-TRANSITION ] && _fs_v=NO-PAUSE
    fi
    if [ "$_fs_v" = CLEAN ] && ! fstress_hold "${STRESS_CYCLE_HOLD:-6}"; then _fs_v="$FS_REASON"; fi
    while IFS="	" read -r _fs_node _fs_ev _fs_orig; do
      wr "$_fs_node" "$_fs_orig" || _fs_v=RESTORE-FAILED
    done < "$_fs_nodes"
    if [ "$_fs_v" = CLEAN ] && ! fstress_wait 1 cycle-resume 90; then
      _fs_v="$FS_REASON"
      [ "$_fs_v" != NO-TRANSITION ] || { _fs_v=RESUME-FAIL; _fs_resume_bad=1; }
    fi
    _fs_cycle=$(( _fs_cycle + 1 ))
  done
  log "  $_fs_lbl: pause/resume cycles=$_fs_cycle -> $_fs_v"
  recover_online 8 >/dev/null 2>&1
  if [ "$_fs_v" != CLEAN ]; then
    case "$_fs_v" in
      DEADLINE|THERMAL|UNKNOWN-*|INCONCLUSIVE-*)
        log "    -> INCONCLUSIVE ($_fs_v): not confirmed; earlier evidence retained with needs-test confidence."
        return 0;;
    esac
    log "    -> DISCARDED ($_fs_v): failed the functional gate. Re-picking the next-best finalist."
    REASSERT="$REASSERT|$_fs_lbl"
    # A hold failure is not evidence of a failed resume or a latching switch.
    if [ "$_fs_resume_bad" = 1 ]; then
      STUCKS="$STUCKS|$_fs_lbl"; RESUMES="$RESUMES|$_fs_lbl=STUCK"
    fi
    drop_finalist "$_fs_lbl" "$_fs_cfg"
    if [ "$_fs_lbl" = "$le_enf" ]; then
      LEVELOK="$(list_drop "$LEVELOK" "$le_enf")"; le_enf=; LVL_BY_ACC=0
    fi
    return 1
  fi
  _FS_UNVERIFIED=
  log "    -> CONFIRMED: held under load; keeping it as the top pick."
  return 0; }

note_for(){ case "$1" in
  native-level)   echo "firmware limit -- reliable and no battery cycling when it truly enforces";;
  cut)            echo "charge stop observed; charger-powered bypass not established";;
  bypass)         echo "gentlest (battery idle), but verify it holds -- charge-pump phones can fake idle";;
  drain)          echo "stops charge but the battery slowly drains while plugged";;
  native-accepts) echo "firmware limit accepts the value but enforcement is unconfirmed -- re-test at your real cap";;
  throttle)       echo "only SLOWS charging -- may not hold a hard cap";;
  leaky)          echo "re-arms even when re-applied every poll -- can overcharge; not recommended";;
  reassert)       echo "re-arms (the daemon must keep re-applying it to hold)";;
  *)              echo "";;
esac; }

path_note(){ case "$1" in
  level|native-level|native-accepts) echo "";;
  cut|drain|bypass) echo "verified for the charger used in THIS test -- some phones (esp. fast USB-PD) change behaviour by charge path; if charging looks uncapped on another charger, re-run, and prefer a firmware %-limit if your phone has one";;
  *) echo "";;
esac; }

native_verdict(){
  [ "$3" = 1 ] && { echo accepts; return; }
  { [ "$1" = 0 ] && [ "${2:-3}" -lt 3 ] 2>/dev/null && [ "$4" = 0 ]; } && { echo verified; return; }
  echo accepts; }

is_pump(){ case "$1" in *bq2597*|*ln8000*|*ln8410*|*sc854*|*sc855*|*pca94*|*pca12*|*upm672*|*mp2762*|*nu2105*) return 0;; *) return 1;; esac; }
pump_conf(){
  [ "$1" = verified ] || { echo "$1"; return; }
  case "$2" in
    bypass|cut|drain) ;;
    level|native-level) echo verified; return;;
    *) echo needs-test; return;;
  esac
  [ "${4:-0}" = 1 ] && { echo verified; return; }
  is_pump "$3" && { echo pump-needs-long-test; return; }
  echo verified; }

artifact_kind(){
  [ "$1" = none ] && { echo no-switch; return; }
  { [ -n "$2" ] && [ "$2" != none ]; } && echo switch || echo no-switch; }

acca_sign(){ case "$1" in inverted) echo n;; normal) echo p;; esac; }
pol_conflict(){
  case "$4" in high|med) :;; *) echo 0; return;; esac
  [ -n "$1" ] && [ "$3" = 1 ] && [ "$1" != "$2" ] && { echo 1; return; }; echo 0; }

base_state_safe(){
  case "$2" in Charging|charging)
    case "$1" in DRAIN|DISCHARGING|CUT) echo CHARGING; return;; esac;;
  esac
  printf '%s' "$1"; }

defer_to_acc(){
  [ -n "$1" ] && return
  [ -n "$2" ] || return
  _dn="${2##*/}"
  case "|$3|$4|" in *"$_dn"*) return;; esac
  printf '%s' "$2"; }

conf_resume(){ _crc="$1"; _crl="$2"; _crr="$3"
  [ "$_crc" = verified ] || { printf '%s' "$_crc"; return; }
  case "$_crr" in
    slow) case "$_crl" in level|native-level) :;; *) _crc=needs-test;; esac;;
    after-reset|after-rekick|stuck|unknown|na|'') _crc=needs-test;;
  esac
  printf '%s' "$_crc"; }

unit_pick(){ [ "${2:-0}" = 1 ] && { printf '%s' "$1"; return; }
  case "${3:-}" in uA*|microamp*) printf uA;; mA*|milliamp*) printf mA;; *) printf '%s' "$1";; esac; }

input_sample(){
  local d n u v uv raw digits prior b0 i0 battery delta specific_low seen=0 uncertain=0 CHGIN_UNIT=${CHGIN_UNIT:-}
  [ "$CHGIN_UNIT" != unknown ] || CHGIN_UNIT=
  # Re-evaluate dormant inputs on every probe; a cached unknown is not a zero reading.
  for d in "${PSY:-/sys/class/power_supply}"/*; do
    [ "$d" = "${BATT:-}" ] && continue
    [ "$(read1 "$d/online")" = 1 ] || continue
    case "$(read1 "$d/type")" in
      [Bb]attery|BMS|bms) continue;;
      USB*|Mains|Wireless|[Ww]ireless) :;;
      *) case "${d##*/}" in usb|ac|dc|wireless|main-charger) :;; *) continue;; esac;;
    esac
    specific_low=0
    for n in "$d/input_current_now" "$d/current_now"; do
      [ -r "$n" ] || continue
      [ "$n" = "${CURF:-}" ] && continue
      [ -n "${CURF:-}" ] && [ "$(readlink -f "$n")" = "$(readlink -f "$CURF")" ] && continue
      seen=1
      raw="$(rd "$n")"
      digits=${raw% *}; digits=${digits#-}; digits=${digits#+}
      case "$digits" in ''|*[!0-9]*) uncertain=1; continue;; esac
      [ "${#digits}" -le 9 ] || { uncertain=1; continue; }
      if [ "$n" = "$d/input_current_now" ] && [ "$(san "$digits")" = 0 ]; then specific_low=1; fi
      # A generic current reading cannot overrule a measured low input on the same supply.
      if [ "$n" = "$d/current_now" ] && [ "$specific_low" = 1 ]; then uncertain=1; continue; fi
      case "$raw" in *' mA') u=mA;; *' uA') u=uA;; *) u="$(node_unit "$n")";; esac
      v="$(rd_current "$n" "$u")" || { uncertain=1; continue; }
      [ "$n" = "$d/input_current_now" ] && [ "$v" -le "${IDLE:-10000}" ] && specific_low=1
      [ "$v" -ge 0 ] 2>/dev/null || { uncertain=1; continue; }
      if [ "${INPUT_BASELINE:-0}" = 1 ]; then
        battery="$(rd_current "${CURF:-}")"
        [ -n "$battery" ] && printf '%s %s %s\n' "$n" "$v" "$battery" >> "$BK/input-baseline"
        continue
      fi
      [ "$v" -gt "${IDLE:-10000}" ] || continue
      if [ -s "${BK:-}/input-baseline" ]; then
        prior="$(awk -v n="$n" '$1==n {print $2, $3; exit}' "$BK/input-baseline")"
        read -r i0 b0 <<EOF
$prior
EOF
        battery="$(rd_current "${CURF:-}")"
        if [ "$v" = "$i0" ] && [ -n "$battery" ] && [ -n "$b0" ]; then
          delta=$((battery - b0)); delta=${delta#-}
          # An unchanged input through a large pack-current transition may be latched telemetry.
          [ "$delta" -le "${THR:-50000}" ] || { uncertain=1; continue; }
        fi
      fi
      uv="$(voltage_uv "$d/voltage_now")"
      [ "$uv" -gt 0 ] && [ "$v" -le 20000000 ] || { uncertain=1; continue; }
      printf 'flowing %s %s %s %s\n' "$n" "$v" "$u" "$uv"
      return
    done
  done
  if [ "$seen" = 1 ] && [ "$uncertain" = 0 ]; then echo low; else echo unknown; fi
}

input_flowing(){
  local first second state n v u uv
  first="$(input_sample)"
  case "$first" in flowing\ *) :;; *) return 1;; esac
  # A one-read transient must not upgrade a stopped battery to charger-powered idle.
  sleep 1
  second="$(input_sample)"
  case "$second" in flowing\ *) :;; *) return 1;; esac
  read -r state n v u uv <<EOF
$second
EOF
  case "$first" in "flowing $n "*) :;; *) return 1;; esac
  if [ -n "${BK:-}" ] && [ -d "$BK" ]; then
    printf '%s source=%s current_uA=%s unit=%s voltage_uV=%s evidence=two-positive-input-samples\n' \
      "$(date +%s)" "$n" "$v" "$u" "$uv" >> "$BK/input-evidence" 2>/dev/null
  fi
  return 0
}

classify_held(){
  local cin onl v
  if [ "$BLINDV" = 1 ]; then
    [ "$BL_ONLINE" = 0 ] && { echo CUT-input; return; }
    _bcc0="$(counter_value "$BATT/charge_counter")"
    if [ -n "$_bcc0" ]; then
      sleep 4
      _bcc1="$(counter_value "$BATT/charge_counter")"
      if [ -n "$_bcc1" ]; then
        _bccd=$((_bcc1 - _bcc0)); _bccda=${_bccd#-}
        if [ "$_bccda" -le 120000 ]; then
          [ "$_bccd" -lt -500 ] && { echo DRAIN; return; }
          if [ "$_bccda" -lt 500 ]; then
            if online_now && input_flowing; then echo BYPASS; else echo CUT; fi
            return
          fi
          [ "$_bccd" -gt 500 ] && { echo NOT-HELD; return; }
        fi
      fi
    fi
    case "$(read_st)" in Discharging|discharging) [ "${WEAK_CHARGER:-0}" = 1 ] || { echo DRAIN; return; };; esac
    case "$(read_st)" in 'Not charging'|'Not-charging'|Idle) echo CUT;; *) echo NOT-HELD;; esac; return
  fi
  case "$CL" in unknown|'') echo NOT-HELD; return;; esac
  online_now || { echo CUT-input; return; }
  if [ "${WEAK_CHARGER:-0}" != 1 ] && [ "$(sgn "$CL")" != "$CHGDIR" ] && [ "$(abs "$CL")" -gt "$IDLE" ] 2>/dev/null; then echo DRAIN; return; fi
  if [ "$(is_idle "$CL")" = 1 ]; then
    onl=1; online_now || onl=0
    cin=0; input_flowing && cin=1
    if [ "$onl" = 0 ]; then echo CUT-input
    elif [ "$cin" = 1 ]; then echo BYPASS
    else echo CUT; fi
    return
  fi
  [ "$(abs "$CL")" -le "${THR:-0}" ] 2>/dev/null && { echo THROTTLE; return; }
  echo CUT; }

on_sane(){
  local _os_l _os_on _os_ref
  _os_l="$1"
  [ "$_os_l" = "${_os_l%% *} 0 1" ] && command -v mtk_current_flag >/dev/null 2>&1 \
    && mtk_current_flag "${_os_l%% *}" && return 0
  case "$_os_l" in
    */constant_charge_current*|*/input_current*|*current_max*) :;;
    *) return 0;;
  esac
  _os_on="$(printf '%s' "$_os_l" | awk '{print $2}')"
  case "${_os_on:-x}" in ''|*[!0-9]*) return 0;; esac
  [ "$_os_on" -lt 1000000 ] 2>/dev/null || return 0
  _os_ref="$(rd1 /sys/class/power_supply/battery/constant_charge_current)"
  case "${_os_ref:-x}" in ''|*[!0-9]*) _os_ref=0;; esac
  [ "$_os_ref" -gt $(( _os_on * 2 )) ] 2>/dev/null || return 0
  log "  [on-value rejected] ${2:-$_os_l} -- ON=${_os_on} was read while charging was paused/throttled (node elsewhere reports ${_os_ref}); not offered as a config line"
  return 1
}

route_hit(){
  rh_cfg="$(printf '%s' "$3" | sed 's/ (.*$//')"
  on_sane "$rh_cfg" "$2" || rh_cfg=
  case "$1" in
    NOT-HELD)
      NOTHELD="$NOTHELD|$2"; reg_add not-held "" no-effect "$2"
      log "  [not a switch] $2 -- charge_counter kept RISING through the hold window; not offered"
      return 1;;
    THROTTLE)
      THROTTLE="$THROTTLE|$2"; reg_add throttle "$rh_cfg" throttle "$2"
      log "  [throttle] $2 -- current reduced but not stopped; recorded as THROTTLE, not a cut"
      return 1;;
  esac
  case "$1" in
    BYPASS) BYPASS="$BYPASS|$2"; [ -n "$CFG_BYPASS" ] || [ -z "$rh_cfg" ] || CFG_BYPASS="$rh_cfg";;
    DRAIN) DRAIN="$DRAIN|$2"; [ -n "$CFG_DRAIN" ] || [ -z "$rh_cfg" ] || CFG_DRAIN="$rh_cfg";;
    *) CUT="$CUT|$2"; [ -n "$CFG_CUT" ] || [ -z "$rh_cfg" ] || CFG_CUT="$rh_cfg";;
  esac
  reg_add "$1" "$rh_cfg" holds-alone "$2"
  WORKING="${WORKING:-$2 ($1)}"
  [ -n "$rh_cfg" ] && ADDLINES="$ADDLINES
    $3"
  return 0; }

label_path(){ local lpp; lpp="$1"
  case "$lpp" in
    "fcc-zero "*) lpp="${lpp#fcc-zero }";;
    "voltage-cap "*) lpp="${lpp#voltage-cap }";;
    "[ACC] "*) lpp="${lpp#\[ACC\] }";;
    "[NEW] "*) lpp="${lpp#\[NEW\] }";;
    "[NEW:safe] "*) lpp="${lpp#\[NEW:safe\] }";;
    "["*"] "*) lpp="${lpp#*] }";;
  esac
  printf '%s' "${lpp%%=*}"; }

# Self-test
selftest(){ _sp=0; _sf=0
  _ck(){ if [ "$2" = "$3" ]; then _sp=$((_sp+1)); else echo "  FAIL $1: got='$2' want='$3'"; _sf=$((_sf+1)); fi; }
  echo "== AMPS v$V self-test (pure polarity + state) =="
  _ck chg+pos    "$(learn_chgdir Charging p 1)"        "p med"
  _ck chg+neg    "$(learn_chgdir Charging n 1)"        "n med"
  _ck dis+pos    "$(learn_chgdir Discharging p 1)"     "n med"
  _ck dis+neg    "$(learn_chgdir Discharging n 1)"     "p med"
  _ck notchg+pos "$(learn_chgdir 'Not charging' p 1)"  "n med"
  _ck idle+neg   "$(learn_chgdir Idle n 1)"            "n med"
  _ck full+pos   "$(learn_chgdir Full p 1)"            "p med"
  _ck unk+pos    "$(learn_chgdir Unknown p 1)"         "p med"
  _ck belowthr   "$(learn_chgdir Charging p 0)"        "p low"
  _ck n_charge   "$(classify_state 1 1 500 normal 10)"    CHARGING
  _ck n_cut      "$(classify_state 1 0 0 normal 10)"      CUT
  _ck n_bypass   "$(classify_state 1 1 0 normal 10)"      BYPASS
  _ck n_drain    "$(classify_state 1 1 -500 normal 10)"   DRAIN
  _ck n_dischg   "$(classify_state 0 0 -500 normal 10)"   DISCHARGING
  _ck n_standby  "$(classify_state 0 0 0 normal 10)"      STANDBY
  _ck n_mislabel "$(classify_state 0 0 500 normal 10)"    MISLABEL
  _ck i_charge   "$(classify_state 1 1 -500 inverted 10)" CHARGING
  _ck i_drain    "$(classify_state 1 1 500 inverted 10)"  DRAIN
  _ck i_dischg   "$(classify_state 0 0 500 inverted 10)"  DISCHARGING
  _ck i_mislabel "$(classify_state 0 0 -500 inverted 10)" MISLABEL
  _ck plus200dis "$(classify_state 1 1 200 inverted 10)"  DRAIN
  _ck cutinload  "$(classify_state 1 0 -500 normal 10)"   CUT
  _ck icutinload "$(classify_state 1 0 500 inverted 10)"  CUT
  _ck cutinload0 "$(classify_state 1 0 -5 normal 10)"     CUT
  _ck u_throttle   "$(classify_unheld -600 -700 Charging Charging 0 1000 10 0)"      THROTTLE
  _ck u_transient  "$(classify_unheld -300 -2000 Charging Charging 0 1000 10 0)"     NONE
  _ck u_noeffect   "$(classify_unheld -1900 -2000 Charging Charging 0 1000 10 0)"    NONE
  _ck u_statuscut  "$(classify_unheld 5 5 Discharging 'Not charging' 1 1000 10 0)"   CUT
  _ck u_blind_cut  "$(classify_unheld 0 0 'Not charging' 'Not charging' 1 1000 10 1)" CUT
  _ck u_blind_nthr "$(classify_unheld -600 -700 Charging Charging 0 1000 10 1)"      NONE
  _ck u_idlefloor  "$(classify_unheld -600 -5 Charging Charging 0 1000 10 0)"        NONE
  _ck cr_stuck     "$(conf_resume verified cut stuck)"          needs-test
  _ck cr_slow_cut  "$(conf_resume verified cut slow)"           needs-test
  _ck cr_slow_lvl  "$(conf_resume verified level slow)"         verified
  _ck cr_reset     "$(conf_resume verified bypass after-reset)" needs-test
  _ck cr_rekick    "$(conf_resume verified drain after-rekick)" needs-test
  _ck cr_unknown   "$(conf_resume verified bypass unknown)"     needs-test
  _ck cr_ok        "$(conf_resume verified cut ok)"             verified
  _ck cr_na        "$(conf_resume verified cut na)"             needs-test
  _ck cr_keepslow  "$(conf_resume unconfirmed cut stuck)"       unconfirmed
  _ck up_hw_wins   "$(unit_pick uA 1 mA)"                       uA
  _ck up_hw_agrees "$(unit_pick uA 1 uA)"                       uA
  _ck up_acc_fills "$(unit_pick mA 0 uA)"                       uA
  _ck up_acc_mA    "$(unit_pick uA 0 mA)"                       mA
  _ck up_no_acc    "$(unit_pick uA 0 '')"                       uA
  _ck up_junk_acc  "$(unit_pick mA 0 wat)"                      mA
  _ck reco_native     "$(reco_pick nat bx cx ux dx ax tx)"     "nat|native-level"
  LVL_DRAIN=
  _ck lp_keep         "$(lvl_pick nat cx)"                     nat
  LVL_DRAIN="|nat"
  _ck lp_drain_cut    "$(reco_pick "$(lvl_pick nat cx)" '' cx '' '' '' '')"  "cx|cut"
  _ck lp_drain_byp    "$(reco_pick "$(lvl_pick nat bx)" bx '' '' '' '' '')"  "bx|bypass"
  _ck lp_drain_alone  "$(reco_pick "$(lvl_pick nat '')" '' '' '' dx '' '')" "nat|native-level"
  _ck lp_drain_other  "$(lvl_pick other cx)"                   other
  LVL_DRAIN=
  _ck reco_bypassV    "$(reco_pick '' bx cx ux dx ax tx)"      "bx|bypass"
  _ck reco_cut        "$(reco_pick '' '' cx '' dx ax tx)"      "cx|cut"
  _ck reco_unverif_bp "$(reco_pick '' '' '' ux dx ax tx)"      "ux|bypass"
  _ck reco_drain      "$(reco_pick '' '' '' '' dx ax tx)"      "dx|drain"
  _ck reco_naccept    "$(reco_pick '' '' '' '' '' ax tx)"      "ax|native-accepts"
  _ck reco_throttle   "$(reco_pick '' '' '' '' '' '' tx)"      "tx|throttle"
  _ck reco_none       "$(reco_pick '' '' '' '' '' '' '')"      ""
  _ck reco_bypassV_beats_cut       "$(reco_pick '' bx cx '' '' '' '')"  "bx|bypass"
  _ck reco_bypass_beats_cut        "$(reco_pick '' '' cx bx '' '' '')"  "bx|bypass"
  _ck reco_unverified_bypass_only  "$(reco_pick '' '' '' bx '' '' '')"  "bx|bypass"
  _ck note_cut       "$(note_for cut)"     "charge stop observed; charger-powered bypass not established"
  _ck note_bypass_y  "$([ -n "$(note_for bypass)" ] && echo y)"  y
  _ck note_unknown   "$(note_for zzz)"     ""
  _ck split_lbl  "$(_lblof 'charge_control_limit=6|bypass')"  "charge_control_limit=6"
  _ck split_cls  "$(_clsof 'charge_control_limit=6|bypass')"  bypass
  _ck nv_verified "$(native_verdict 0 0 0 0)"  verified
  _ck nv_blind    "$(native_verdict 0 0 1 0)"  accepts
  _ck nv_rearm    "$(native_verdict 0 0 0 1)"  accepts
  _ck nv_charging "$(native_verdict 1 3 0 0)"  accepts
  _ck field_enforced "$(native_verdict 0 1 0 0)" verified
  _ck field_accepts  "$(native_verdict 1 1 0 0)" accepts
  _ck pnote_level    "$(path_note level)"  ""
  _ck pnote_cut_y    "$([ -n "$(path_note cut)" ] && echo y)"    y
  _ck pnote_drain_y  "$([ -n "$(path_note drain)" ] && echo y)"  y
  _ck pump_bypass_longok  "$(pump_conf verified bypass ln8000_charger 1)"      verified
  _ck pump_bypass_short   "$(pump_conf verified bypass ln8000_charger 0)"      pump-needs-long-test
  _ck pump_cut_short      "$(pump_conf verified cut bq2597x 0)"               pump-needs-long-test
  _ck pump_cut_longok     "$(pump_conf verified cut bq2597x 1)"               verified
  _ck pump_nonpump_cut    "$(pump_conf verified cut qcom,qpnp-smb5 0)"        verified
  _ck pump_nonpump_byp    "$(pump_conf verified bypass qti_battery_charger 0)" verified
  _ck pump_level_passthru "$(pump_conf verified native-level ln8000 0)"       verified
  _ck art_verified    "$(artifact_kind verified 'x 0 1')"               switch
  _ck art_needstest   "$(artifact_kind needs-test 'x 0 1')"             switch
  _ck art_pump        "$(artifact_kind pump-needs-long-test 'x 0 1')"   switch
  _ck art_latch       "$(artifact_kind latch-needs-rearm 'x 0 1')"      switch
  _ck art_unconf      "$(artifact_kind unconfirmed 'x 0 1')"            switch
  _ck art_history     "$(artifact_kind from-ACC-history 'x 0 1')"       switch
  _ck art_none        "$(artifact_kind none 'x 0 1')"                   no-switch
  _ck art_nosuggest   "$(artifact_kind verified '')"                    no-switch
  _ck art_suggnone    "$(artifact_kind needs-test none)"               no-switch
  _ck pol_oneplus_quick "$(pol_conflict n p 1 high)"   1
  _ck pol_oneplus_deep  "$(pol_conflict p n 1 high)"   1
  _ck pol_agree         "$(pol_conflict p p 1 high)"   0
  _ck pol_lowcur        "$(pol_conflict n p 0 high)"   0
  _ck pol_lowconf       "$(pol_conflict n p 1 low)"    0
  _ck pol_noacca        "$(pol_conflict '' p 1 high)"  0
  _ck accasign_inv      "$(acca_sign inverted)"        n
  _ck accasign_normal   "$(acca_sign normal)"          p
  _ck accasign_unknown  "x$(acca_sign unknown)"        x
  _ck accasign_empty    "x$(acca_sign '')"             x
  _ck accasign_garbage  "x$(acca_sign weird-value)"    x
  _ck bss_drain_chg     "$(base_state_safe DRAIN Charging)"        CHARGING
  _ck bss_disch_full    "$(base_state_safe DISCHARGING Full)"      DISCHARGING
  _ck bss_cut_chg       "$(base_state_safe CUT Charging)"          CHARGING
  _ck bss_drain_disch   "$(base_state_safe DRAIN Discharging)"     DRAIN
  _ck bss_charging_chg  "$(base_state_safe CHARGING Charging)"     CHARGING
  _ck bss_bypass_chg    "$(base_state_safe BYPASS Charging)"       BYPASS
  _ck bss_drain_unknown "$(base_state_safe DRAIN Unknown)"         DRAIN
  _ck defer_real        "x$(defer_to_acc 1 /sys/x/mmi_charging_enable '' '')"   x
  _ck defer_noacc       "x$(defer_to_acc '' '' '' '')"                          x
  _ck defer_fires       "$(defer_to_acc '' /sys/x/mmi_charging_enable '' '')"   /sys/x/mmi_charging_enable
  _ck defer_stuck       "x$(defer_to_acc '' /sys/x/mmi_charging_enable '|mmi_charging_enable=STUCK' '')"  x
  _ck defer_reassert    "x$(defer_to_acc '' /sys/x/input_suspend '' '|input_suspend')"                    x
  _ck san_octal      "$(san 00500)"   500
  _ck san_octal2     "$(san 0010)"    10
  _ck san_plus       "$(san +5)"      5
  _ck san_negz       "$(san -00040)"  -40
  _ck san_zero       "$(san 0)"       0
  _ck san_plain      "$(san 435486)"  435486
  _ck san_neg        "$(san -250)"    -250
  _ck lcd_full_p     "$(learn_chgdir Full p 1)"          "p med"
  _ck lcd_disch_p    "$(learn_chgdir Discharging p 1)"   "n med"
  _ck lcd_charging   "$(learn_chgdir Charging p 1)"      "p med"
  _ck fs_clean       "$(fstress_verdict 0 12 0)"    CLEAN
  _ck fs_clean_stray "$(fstress_verdict 1 12 0)"    CLEAN
  _ck fs_clean_short "$(fstress_verdict 2 12 0)"    CLEAN
  _ck fs_rearm_all   "$(fstress_verdict 12 12 0)"   REARM
  _ck fs_rearm_qtr   "$(fstress_verdict 4 12 0)"    REARM
  _ck fs_rearm_min   "$(fstress_verdict 3 12 0)"    CLEAN
  _ck fs_leak_flat   "$(fstress_verdict 0 12 1)"    INCONCLUSIVE-CAPACITY
  _ck fs_leak_over   "$(fstress_verdict 12 12 2)"   INCONCLUSIVE-CAPACITY
  _ck fs_live_leak   "$(fstress_verdict 0 12 0 bypass 12)" LEAK
  _ck fs_live_stray  "$(fstress_verdict 0 12 0 bypass 2)"  CLEAN
  _ck fs_lvl_churn   "$(fstress_verdict 12 12 0 native-level)" CLEAN
  _ck fs_lvl_capd1   "$(fstress_verdict 12 12 1 native-level)" CLEAN
  _ck fs_lvl_capd5   "$(fstress_verdict 12 12 5 native-level)" CLEAN
  _ck fs_lvl_qtr     "$(fstress_verdict 4 12 0 native-level)"  CLEAN
  _ck fs_cut_rearm   "$(fstress_verdict 12 12 0 cut)"          REARM
  _ck fs_cut_leak    "$(fstress_verdict 0 12 1 cut)"           INCONCLUSIVE-CAPACITY
  _ck fs_leak_neg    "$(fstress_verdict 0 12 -1)"   CLEAN
  _ck fs_bad_input   "$(fstress_verdict x y z)"     CLEAN
  _ck ft_a3_ccl      "$(fstress_thermal 6 && echo T || echo F)"    T
  _ck ft_edge_lo     "$(fstress_thermal 1 && echo T || echo F)"    T
  _ck ft_edge_hi     "$(fstress_thermal 10 && echo T || echo F)"   T
  _ck ft_pctcap      "$(fstress_thermal 100 && echo T || echo F)"  F
  _ck ft_above       "$(fstress_thermal 11 && echo T || echo F)"   F
  _ck ft_zero        "$(fstress_thermal 0 && echo T || echo F)"    F
  _ck ft_empty       "$(fstress_thermal '' && echo T || echo F)"   F
  _ck ft_garbage     "$(fstress_thermal x9 && echo T || echo F)"   F

  _rh(){ CUT=; CFG_CUT=; BYPASS=; CFG_BYPASS=; DRAIN=; CFG_DRAIN=; NOTHELD=; THROTTLE=; WORKING=; ADDLINES=
    route_hit "$1" testlbl "battery/foo 1 0" >/dev/null 2>&1
    _rhr=none
    [ -n "$CUT" ] && _rhr=cut
    [ -n "$NOTHELD" ] && _rhr=nothold
    [ -n "$THROTTLE" ] && _rhr=throttle
    [ -n "$BYPASS" ] && _rhr=bypass
    printf %s "$_rhr:${CFG_CUT:-nocfg}"; }
  _ck rh_cut       "$(_rh CUT)"       "cut:battery/foo 1 0"
  _ck rh_bypass    "$(_rh BYPASS)"    "bypass:nocfg"
  _ck rh_nothold   "$(_rh NOT-HELD)"  "nothold:nocfg"
  _ck rh_throttle  "$(_rh THROTTLE)"  "throttle:nocfg"

  _ck lp_acc     "$(label_path "[ACC] battery/input_suspend=1")"       battery/input_suspend
  _ck lp_new     "$(label_path "[NEW] battery/input_suspend=1")"       battery/input_suspend
  _ck lp_newsafe "$(label_path "[NEW:safe] battery/input_suspend=1")"  battery/input_suspend
  _ck lp_gen     "$(label_path "[GEN:x] battery/input_suspend=1")"     battery/input_suspend
  _ck lp_learn   "$(label_path "[LEARN r1] battery/input_suspend=1")"  battery/input_suspend
  _ck lp_super   "$(label_path "[SUPER] battery/input_suspend=1")"     battery/input_suspend
  _ck lp_shape   "$(label_path "[SHAPE] battery/input_suspend=1")"     battery/input_suspend
  _ck lp_f5a     "$(label_path "[F5a] battery/input_suspend=1")"       battery/input_suspend
  _ck lp_fcc     "$(label_path "fcc-zero battery/foo=0")"              battery/foo
  _ck lp_plain   "$(label_path "battery/foo=0")"                       battery/foo

  _le(){ LEVELOK="$1"; level_enf; }
  _ck le_ro       "$(_le "nodeA(ro)")"                ""
  _ck le_accepts  "$(_le "nodeB(accepts)")"           ""
  _ck le_both     "$(_le "nodeA(ro)|nodeB(accepts)")" ""
  _ck le_real     "$(_le "nodeA(ro)|nodeC")"          nodeC
  _ck le_empty    "$(_le "")"                         ""

  _lw(){ LEVELOK="$1"; level_writable; }
  _ck lw_ro        "$(_lw "nodeA(ro)")"                        ""
  _ck lw_accepts   "$(_lw "nodeB(accepts)")"                   "nodeB(accepts)"
  _ck lw_enforced  "$(_lw "nodeC")"                            "nodeC"
  _ck lw_mixed     "$(_lw "nodeA(ro)|nodeB(accepts)")"         "nodeB(accepts)"
  _ck lw_reco_pick "$(_lw "nodeA(ro)|nodeC" | sed -n '1p')"    "nodeC"
  _ck lw_empty     "$(_lw "")"                                 ""

  _chd(){ BLINDV=0; CHGDIR=p; CHGIN=; WEAK_CHARGER=0; THR=50000; IDLE=10000; CL="$1"
    online_now(){ return 0; }; read_st(){ echo Charging; }; ex(){ return 1; }
    input_sample(){ echo unknown; }
    classify_held; }
  _ck ch_idle     "$(_chd 5000)"    CUT
  _ck ch_trickle  "$(_chd 30000)"   THROTTLE
  _ck ch_near_thr "$(_chd 49999)"   THROTTLE
  _ck ch_zero     "$(_chd 0)"       CUT
  echo "== self-test: $_sp passed, $_sf failed =="
  [ "$_sf" = 0 ]; }

case "${1:-}" in
  --selftest) selftest; exit $?;;
  --version)  echo "AMPS v$V${_AMPSID:+ [$_AMPSID]} (Adaptive Multi-device Probe & Selector)"; exit 0;;
  --probe)    PROBE=1;;
esac
med3(){ a="$1"; b="$2"; c="$3"
  if [ "$a" -le "$b" ]; then
    if [ "$b" -le "$c" ]; then echo "$b"; elif [ "$a" -le "$c" ]; then echo "$c"; else echo "$a"; fi
  else
    if [ "$a" -le "$c" ]; then echo "$a"; elif [ "$b" -le "$c" ]; then echo "$c"; else echo "$b"; fi
  fi; }
# A COLLAPSED READING IS NOT AN ORIGINAL VALUE.
#
# snap_add is first-wins by design: the first reading is the pristine one and a later probe must not
# overwrite it. That is right for a switch, and wrong for a current limit, because the probes
# THEMSELVES collapse those. The Pixel-group path snaps its nodes long after the input_suspend
# tests have run, so the "original" recorded for usb/current_max could be the 0 that suspend left
# behind. icl_repair then skips any entry whose original is 0 (it cannot tell a real 0 from this
# one), and the restore replays 0 -- leaving the port at 0 A with nothing reporting a fault.
#
# Do not probe a current-limit node against a collapsed zero baseline. A later
# snap_add can capture a positive baseline. Scoped to */current_max only: zero is
# a meaningful original for input_suspend and other boolean controls.
snap_add(){
  local value
  ex "$1" || return 1
  kernel_owned_probe "$1" && return 1
  case "$1" in */apsd_rerun|*/rerun_aicl) return 0;; esac
  # These write-only flags have no getter; defaults_native restores known enable.
  mtk_current_flag "$1" && return 0
  [ -f "$SNAP" ] || return 1
  # The durable snapshot is authoritative, even if writing its index failed.
  awk -F'	' -v p="$1" '$1==p && $2!=""{found=1} END{exit !found}' "$SNAP" 2>/dev/null && return 0
  value="$(rd "$1" | sed -n '1p')"
  [ -n "$value" ] || return 1
  case "$1" in */current_max) [ "$value" != 0 ] || return 1;; esac
  printf '%s\t%s\n' "$1" "$value" >> "$SNAP" || return 1
  # Some Android shells report a successful builtin write even when storage
  # refuses it. Read the saved value back before touching the hardware.
  awk -F'\t' -v p="$1" -v v="$value" '$1==p && $2==v{found=1} END{exit !found}' "$SNAP" 2>/dev/null || return 1
  printf '%s\n' "$1" >> "$SNLIST" || :
  return 0
}

now(){ rd /proc/uptime | cut -d. -f1; }
START="$(san "$(now)")"
over(){ n="$(san "$(now)")"; [ "$n" -gt 0 ] || return 1; [ $(( n - START )) -ge "$MAXSEC" ]; }
over_by(){ n="$(san "$(now)")"; [ "$n" -gt 0 ] || return 1; [ $(( n - START + $1 )) -ge "$MAXSEC" ]; }

NAME_RE='charg|enable|suspend|disable|bypass|ichg|fcc|aicr|input_current|constant_charge|current_max|chg_en|wired_chg|charge_disable|charging_enable|batt_full|stop_level|start_level|control_(end|start)|upper_limit|mmi|slate_mode|night_charg|charger_limit|chg_enable|smart_charging|batt_protect|charging_state|charge_pause|slow_charg'
DENY_RE='uevent|/type$|/present$|/status$|/health$|_raw|counter|_now$|_avg$|charge_full|cycle|voltage|temp|therm|time_to|/power/|subsystem|charge_log|safety_timer|factory|test_mode|/fg_|_fg/|batt_range|update_now|/capacity$|hiz|power_path|store_mode|regulator|/otg|vbus|wireless_boost|cool_mode|cool_down|system_temp|temp_cool|step_charg|restricted|brightness|/led|of_node|/driver/|/module/|/wakeup|/sections/|/notes/|modalias|driver_override|nafg|daemon_disable|/device/modalias|/device/power_supply/'
DIFF_DENY='charge_stats|charge_details|charger_state|charge_stage|/soc$|/msoc$|capacity_level|charge_counter|time_|/online$|input_current_settled|_uv$|_ua$|monotonic|charge_type|charging_speed|charge_deadline|ttf|_dump$|registers|fan_level|dock_'
DDIRS="$PSY /sys/class/qcom-battery /sys/class/oplus_chg /sys/class/oplus_chg/battery /sys/class/hw_power /sys/class/battchg_ext /sys/class/asuslib /sys/class/cms_class /sys/class/nubia_charge /sys/kernel/nubia_charge /proc/mtk_battery_cmd /sys/devices/platform/charger /sys/devices/platform/mt-battery /sys/devices/platform/google,charger /sys/devices/platform/soc/soc:google,charger /sys/devices/platform/lge-unified-nodes /sys/devices/platform/huawei_charger /sys/module/qpnp_adaptive_charge/parameters /sys/module/lge_battery/parameters"
DDIRS_ALL="$DDIRS"

state_dump(){
  local d f v _nl _sd0 _sd1 _sdb
  _sd0="$(san "$(now)")"; _nl="$(printf '\nx')"; _nl="${_nl%x}"
  true > "$1"
  [ -n "${RDM:-}" ] && _sdb="$(bootid)"
  { for d in $DDIRS_ALL; do ex "$d" || continue
      if [ -n "${_sdb:-}" ]; then
        rdd_has "$d" && continue
        [ "${2:-}" = held ] || { printf '%s\t%s\n' "$d" "$_sdb" 2>/dev/null > "$RDM" || :; sync 2>/dev/null || :; }
      fi
      { if [ "$HAVE_TO" = 1 ]; then timeout "$TO" find -L "$d" -maxdepth 2 -type f 2>/dev/null; else find -L "$d" -maxdepth 2 -type f 2>/dev/null; fi; } | awk '!seen[$0]++' | sed -n '1,300p' \
        | grep -Eiv "$DENY_RE" | grep -Ev "$DIFF_DENY" | while read -r f; do
        v="$(rd1 "$f")"
        printf '%s\t%s\n' "$f" "${v%%"$_nl"*}"
      done
    done; [ -z "${_sdb:-}" ] || { rm -f "$RDM" 2>/dev/null; sync 2>/dev/null; }; } | LC_ALL=C tr -dc ' -~\t\n' | tr '|' '_' \
    | awk -F'\t' '{ v = $2; for (i = 3; i <= NF; i++) v = v "_" $i; print $1 "|" substr(v, 1, 40) }' | sort -u > "$1"
  _sd1="$(san "$(now)")"
  [ "$_sd0" -gt 0 ] && [ $(( _sd1 - _sd0 )) -gt "${SD_SECS:-0}" ] && SD_SECS=$(( _sd1 - _sd0 )); return 0
}
diff_pairs(){ awk -F'|' 'NR==FNR{a[$1]=$2;next} ($1 in a)&&a[$1]!=$2{print $1"|"a[$1]"|"$2}' "$1" "$2" 2>/dev/null; }
# A current ceiling can accept zero but reject its saved value under a thermal cap.
# It is not a reversible switch; keep it out of every discovery lane.
DANGER_RE='(^|/)restrict_cur$|(^|[/_])(cali|calibration|calibrate)(_|$)|deep_dischg|battery_ui_|battery_used_flag|sili_spare_power|/item_id$|/device/data$|ship|power_off|poweroff|reboot|shut_down|factory|calib|fw_|firmware|flash|erase|wipe|charging_policy|moisture|water_det|usb_sel|cc_toggle|typec|port_mode|role_|_role|otg|boost|vbus|fastchg_fw|reverse|tx_mode|wireless_tx|wls_|usbpd|pd_active|pdo|vconn|cc_orient|jeita|vfloat|float_volt|_fv$|iterm|aging|atest|mtbf|fuelgauge|cw201|max172|nvmem|nvm|sram|otp|profile|model_data|regulator|power_path|hiz|parallel_disable'

val_class(){ case "$1" in
    on|off|enabled|disabled|true|false) return 0;;
    ''|*[!0-9]*) return 1;;
    [0-9]|[0-9][0-9]|[0-9][0-9][0-9]|[0-9][0-9][0-9][0-9]|[0-9][0-9][0-9][0-9][0-9]|[0-9][0-9][0-9][0-9][0-9][0-9]|[0-9][0-9][0-9][0-9][0-9][0-9][0-9]|[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]) return 0;;
    *) return 1;; esac; }
rel_score(){ case "$1" in
    *charging_enabled*|*battery_charging_enabled*|*charge_enabled*|*charging_enable*|*charge_enable*|*enable_charg*|*input_suspend*|*disable_charg*|*charge_disable*|*batt_slate*|*mmi_charging*|*force_charger_suspend*|*force_usb_suspend*|*bypass_charg*|*charger_bypass*) echo 4;;
    *charg*|*chg*) echo 3;;
    *suspend*|*enable*|*disable*|*slate*|*mmi*|*protect*|*bypass*) echo 2;;
    *) echo 1;; esac; }
bool_like(){ case "$1" in 0|1|on|off|enabled|disabled|true|false|low|high) return 0;; *) return 1;; esac; }
flip_val(){ case "$1" in 0) echo 1;; 1) echo 0;; on) echo off;; off) echo on;; enabled) echo disabled;; disabled) echo enabled;; true) echo false;; false) echo true;; low) echo high;; high) echo low;; *) echo "";; esac; }
safe_to_write(){ st_bn="${1##*/}"
  bl_has "$1" && return 1
  [ "${UNKNOWN:-0}" = 1 ] && return 1
  printf '%s' "$1" | grep -Eiq "$DANGER_RE" && return 1
  printf '%s' "$st_bn" | grep -Eiq "$EFFECT_RE" && return 1
  printf '%s' "$st_bn" | grep -Eq "^($TRUST_RE)$" && return 0
  return 1; }
SUPERDENY_RE='cc_soc|/soc$|_soc$|msoc|rsoc|soc_now|soc_ajust|soc_adjust|coulomb|/bms|_bms|-bms|/fuel|gauge|/fg_|_fg$|/maxfg/|cc_step|cv_step|usb_role|typec|moisture|/lpd|pd_disabled|pd_current|pd_curr|pdo_|pps_|apdo|/vreg|temp|therm|batt_verify|pagenumber|authen'
SHAPEDENY_RE='reset|reboot|shutdown|poweroff|/display|panel|backlight|/lcd|modem|/radio|baseband|/fan|/gpio|/led|/key|vibrat|haptic|camera|torch|/cpu|/clk|/dma|/rtc|/nfc|/wlan|/wifi|/bt_|bluetooth|/sim|sdcard|/sec_|sysrq|crash|panic|/dump|recovery|fastboot|download|/audio|/sound|/sensor|proximity|fingerprint|host_mode|dual_role|peripheral|latch|fuse|efuse|oneshot|one_shot|activat|write_protect|wprotect|_lock$|/lock|perm_|_perm$|align|sbu|force_epp|contaminant|accessor|sink_current|sdp_enum|update_sdp|qien|aacp|aafv|aacr|cal_mode|cal_state|sr_state|_state$|_status$|_type$|_filtered|has_wlc|txdone|rxdone|txbusy|aicl_delay|aicl_icl|irq_hpd|trickle_dry|trickle_version|trickle_cnt_thr|/count$|usb_limit|/compatibility|log_current|resistance_id|/wireless/device/|/frs$|gpp_enhanced|mitigate_threshold|negopower|rxlen|dc_icl|short_c_|call_mode|time_zone|em_mode|endurance|bcc_|ufcs|voocchg|ppschg|quick_mode|chg_i2c|i2c_err|notify_code|batt_cb|smartchg|parallel_chg|_?learn|fake_|referance_|reference_power|constant_power|remaining_time|average_current|/deltafv|over_peak|battmoni|battcont|blank_status|hifi_|cid_status|chip_ok|_online$|_present$|smart_batt|smb_iin|_iin$|bus_delta|bus_current|tfullq|tremq|fcc_soh|fg1_fastcharge|verify_slave|bap_match|last_node|nvt_|force_.*update|_update_ops|pairing|first_usage|usage_date|dp_dm|comp_clamp|toggle_stat|_reason$|apsd|connector_type|adapter_cc|hvdcp|pe_start'
super_safe(){ _ssbn="${1##*/}"
  bl_has "$1" && return 1
  printf '%s' "$1"     | grep -Eiq "$DANGER_RE"    && return 1
  printf '%s' "$_ssbn" | grep -Eiq  "$EFFECT_RE"    && return 1
  printf '%s' "$1"     | grep -Eiq  "$DENY_RE"      && return 1
  printf '%s' "$1"     | grep -Eiq "$SUPERDENY_RE" && return 1
  printf '%s' "$1"     | grep -Eiq "$SHAPEDENY_RE" && return 1
  printf '%s' "$_ssbn" | grep -Eqi "$NAME_RE"      || return 1
  return 0; }
flag_observe(){ case "|$OBSERVED_ONLY|" in *"|$1 "*) :;; *) OBSERVED_ONLY="$OBSERVED_ONLY|$1 $2"; obs_n=$((obs_n+1));; esac; }

emit_native(){
cat <<EOF
$PSY/battery/input_suspend 0
$PSY/usb/input_suspend 0
$PSY/dc/input_suspend 0
/sys/class/qcom-battery/input_suspend 0
$PSY/battery/battery_input_suspend 0
/sys/class/battchg_ext/*input_suspend 0
$PSY/battery/charging_enabled 1
$PSY/battery/battery_charging_enabled 1
/sys/class/qcom-battery/charging_enabled 1
$PSY/battery/mmi_charging_enable 1
/sys/class/oplus_chg/battery/mmi_charging_enable 1
/sys/oplus/battery/mmi_charging_enable 1
$PSY/battery/op_disable_charge 0
$PSY/battery/batt_slate_mode 0
$PSY/battery/night_charging 0
/sys/class/qcom-battery/night_charging 0
$PSY/battery_ext/smart_charging_interruption 0
/sys/class/cms_class/disable_charge 0
/proc/oplus-votable/CHG_DISABLE/force_active 0
/sys/class/hw_power/charger/charge_data/enable_charger 1
/sys/devices/platform/huawei_charger/enable_charger 1
/sys/class/asuslib/charging_suspend_en 0
/sys/class/asuslib/charger_limit_en 0
/sys/devices/platform/charger/bypass_charger 0
/sys/devices/platform/mt-battery/disable_charger 0
/sys/devices/platform/soc/soc:qcom,pmic_glink/soc:qcom,pmic_glink:qcom,battery_charger/force_charger_suspend 0
/sys/devices/platform/soc/soc:qcom,pmic_glink/soc:qcom,pmic_glink:mmi,qti-glink-charger/force_usb_suspend 0
/sys/devices/platform/google,charger/charge_start_level 99
/sys/devices/platform/soc/soc:google,charger/charge_start_level 99
/sys/devices/platform/google,charger/charge_stop_level 100
/sys/devices/platform/soc/soc:google,charger/charge_stop_level 100
$PSY/battery/charge_control_end_threshold 100
$PSY/battery/charge_control_limit 0
$PSY/charger/charge_control_limit 0
$PSY/battery/batt_full_capacity 100
/sys/module/qpnp_adaptive_charge/parameters/upper_limit -1
/sys/module/lge_battery/parameters/charge_stop_level 100
$PSY/usb/apsd_rerun 1
/sys/class/qcom-battery/apsd_rerun 1
$PSY/battery/rerun_aicl 1
EOF
for dn_mtk in $(mtk_current_flags "$PSY"); do printf '%s 0\n' "$dn_mtk"; done
}
# Recovery
defaults_native(){
  emit_native > "$BK/native.txt" 2>/dev/null || :
  while read -r dn_p dn_v; do
    [ -n "$dn_p" ] || continue
    for dn_f in $dn_p; do ex "$dn_f" || continue; snap_add "$dn_f"; wr "$dn_f" "$dn_v"; done
  done < "$BK/native.txt"
  ex /proc/mtk_battery_cmd/current_cmd && { snap_add /proc/mtk_battery_cmd/current_cmd; wr /proc/mtk_battery_cmd/current_cmd "0 0"; }
  ex /proc/mtk_battery_cmd/en_power_path && { snap_add /proc/mtk_battery_cmd/en_power_path; wr /proc/mtk_battery_cmd/en_power_path 1; }
  return 0
}

recover_online(){
  _ro_budget="${1:-40}"; _ro_force="${2:-0}"; _ro_i=0; _ro_round=0
  present_now || return 1
  online_now && return 0
  while [ "$_ro_i" -lt "$_ro_budget" ]; do
    [ "$_ro_force" = 1 ] || { [ "$_ro_round" -ge 1 ] && over && break; }
    _ro_round=$((_ro_round+1))
    for _rsp in $BATT/input_suspend $PSY/usb/input_suspend $PSY/dc/input_suspend $BATT/battery_input_suspend /sys/class/qcom-battery/input_suspend $BATT/charge_control_limit; do
      [ -w "$_rsp" ] && wr "$_rsp" 0 2>/dev/null
    done
    for _ren in $BATT/charging_enabled $BATT/battery_charging_enabled $BATT/mmi_charging_enable /sys/class/oplus_chg/battery/mmi_charging_enable; do
      [ -w "$_ren" ] && wr "$_ren" 1 2>/dev/null
    done
    for _rcd in $BATT/charge_disable $PSY/sm7250_bms/charge_disable; do
      [ -w "$_rcd" ] && { snap_add "$_rcd"; wr "$_rcd" 0 2>/dev/null; }
    done
    if [ "$_ro_round" -ge 2 ] && [ -w "$BATT/input_suspend" ]; then
      wr "$BATT/input_suspend" 1 2>/dev/null; sleep 1; wr "$BATT/input_suspend" 0 2>/dev/null; _ro_i=$((_ro_i+1))
    fi
    for _ron in $PSY/usb/apsd_rerun /sys/class/qcom-battery/apsd_rerun $BATT/rerun_aicl /sys/class/qcom-battery/rerun_aicl; do
      [ -w "$_ron" ] && wr "$_ron" 1 2>/dev/null
    done
    _roj=0
    while [ "$_roj" -lt 8 ] && [ "$_ro_i" -lt "$_ro_budget" ]; do
      online_now && return 0
      sleep 1; _roj=$((_roj+1)); _ro_i=$((_ro_i+1))
    done
  done
  [ -w "$BATT/input_suspend" ] && { _rfin="$(read1 "$BATT/input_suspend")"; [ "$_rfin" = 1 ] && wr "$BATT/input_suspend" 0 2>/dev/null; }
  if ! online_now; then
    if ! ex "$PSY/usb/apsd_rerun" && ! ex "$BATT/rerun_aicl" && ! ex /sys/class/qcom-battery/apsd_rerun; then
      log "  [recover] charger still offline and this SoC has no APSD/AICL re-kick node ($(getprop ro.board.platform 2>/dev/null)) -- if replug fixes it, tell us which /sys node your kernel toggles so we can add it"
    fi
    return 1
  fi
  return 0
}

icl_repair(){
  _icr=
  while IFS="	" read -r _ip _iv; do
    case "$_ip" in */current_max) :;; *) continue;; esac
    case "${_ip%/*}" in */usb|*/main|*/main-charger|*/mainchg|*/charger|*/gccd|*/bbc) :;; *) continue;; esac
    case "${_iv:-x}" in ''|0|*[!0-9]*) continue;; esac
    _ic="$(rd "$_ip" | sed -n '1p')"
    case "${_ic:-x}" in ''|*[!0-9]*) continue;; esac
    [ "$(( _ic * 2 ))" -lt "$_iv" ] 2>/dev/null || continue
    wr "$_ip" "$_iv"; sleep 2
    _ic2="$(rd "$_ip" | sed -n '1p')"
    _icr="$_icr ${_ip##*/} $_ic->${_ic2:-?} (was $_iv)"
  done < "$SNAP"
  [ -n "$_icr" ] && log "  charge speed re-armed -- the firmware had left the input current collapsed after its own pause:$_icr"
  return 0
}

# Verify only after the whole replay: coupled nodes may undo earlier writes.
# Keep exact paths; two supplies can expose the same basename.
restore_verify(){
  local p v rb
  fail=0; rbfails=; rbmoved=; RESTORE_EVIDENCE=0
  [ -r "$SNAP" ] || { fail=1; rbfails=" saved controls unavailable"; return 1; }
  true > "$BK/restore-failed.tsv" || { fail=1; rbfails=" verification evidence unavailable"; return 1; }
  while IFS="	" read -r p v; do
    [ -n "$p" ] || continue
    case "$p" in
      */input_current_limited|*/bcc_parms|*/battery_rm|*/resistance|*/ssoc_details|*/charger_temp|*/die_health) continue;;
    esac
    rb="$(rd "$p" | sed -n '1p')"
    if ex "$p" && [ -n "$rb" ] && [ "$rb" != "$v" ] && fw_moved "$p" "$rb"; then
      rbmoved="$rbmoved $p($v->$rb)"
    elif ! ex "$p" || [ -z "$v" ] || [ -z "$rb" ] || [ "$rb" != "$v" ]; then
      fail=$((fail+1)); rbfails="$rbfails $p(want=$v got=${rb:-unavailable})"
      printf '%s\t%s\t%s\n' "$p" "$v" "${rb:-unavailable}" >> "$BK/restore-failed.tsv" || return 1
    fi
  done < "$SNAP"
  # A partial/failed evidence write must not make omitted paths look healthy.
  [ -f "$BK/restore-failed.tsv" ] &&
    [ "$(wc -l < "$BK/restore-failed.tsv" | tr -d ' ')" = "$fail" ] || {
      fail=$((fail+1)); rbfails="$rbfails verification evidence incomplete"; return 1;
    }
  RESTORE_EVIDENCE=1
  [ "$fail" -eq 0 ]
}
restore_path_clean(){
  local p key failed ignored
  p=$1
  [ "${RESTORE_EVIDENCE:-0}" = 1 ] || return 1
  ex "$p" || return 1
  [ -f "$BK/restore-failed.tsv" ] || return 1
  key="$(readlink -f "$p" 2>/dev/null)"; [ -n "$key" ] || key=$p
  while IFS="	" read -r failed ignored; do
    [ "$failed" != "$p" ] || return 1
    [ "$(readlink -f "$failed" 2>/dev/null)" != "$key" ] || return 1
  done < "$BK/restore-failed.tsv"
  return 0
}
restore_candidate_clean(){ (
  # Every triplet matters, including implicit native start/stop partners.
  set -f; set -- $1
  [ "$#" -ge 3 ] || exit 1
  while [ "$#" -ge 3 ]; do
    restore_path_clean "$1" || exit 1
    case "$1" in
      */charge_stop_level)
        partner="${1%/*}/charge_start_level"
        if ex "$partner" || grep -qF "$partner" "$SNAP"; then restore_path_clean "$partner" || exit 1; fi;;
      */charge_control_end_threshold)
        partner="${1%/*}/charge_control_start_threshold"
        if ex "$partner" || grep -qF "$partner" "$SNAP"; then restore_path_clean "$partner" || exit 1; fi;;
    esac
    shift 3
  done
  [ "$#" = 0 ] || { [ "$#" = 1 ] && [ "$1" = -- ]; }
); }
restore_publish(){
  local key value cfg prefix state published_conf
  [ "${ART_READY:-0}" = 1 ] || return 0
  if [ ! -s "$ART.tmp" ]; then
    ART_READY=0; aconf=needs-test
    rm -f "$ART" "$ART.tmp" "$ART.final"
    log "  ! result staging unavailable; no verified switch exported"
    return 1
  fi
  state=verified; [ "${fail:-0}" -eq 0 ] || state=incomplete
  # Never expose a verified result until cleanup has finished. Existing clients
  # understand needs-test; no new consumer behavior is required to prevent pinning.
  ( while IFS='=' read -r key value; do
    case "$key" in
      conf|alt[0-9]*_conf)
        if [ "$value" = verified ] && [ "${fail:-0}" -gt 0 ]; then
          prefix=${key%conf}; [ -n "$prefix" ] && prefix="${prefix}switch" || prefix=charging_switch
          cfg="$(sed -n "s/^${prefix}=//p" "$ART.tmp" | sed -n '1p')"
          restore_candidate_clean "$cfg" || value=needs-test
        fi;;
      ok) printf 'restoration=%s\nrestoration_unresolved=%s\n' "$state" "${fail:-0}" || exit 1;;
    esac
    printf '%s=%s\n' "$key" "$value" || exit 1
  done < "$ART.tmp" ) > "$ART.final" &&
    [ "$(tail -n1 "$ART.final" 2>/dev/null)" = ok=1 ] &&
    mv -f "$ART.final" "$ART" && chmod 0644 "$ART" || {
      rm -f "$ART" "$ART.final"; log "  ! result publication failed; no verified switch exported"
    }
  rm -f "$ART.tmp"; ART_READY=0
  if [ -s "$ART" ]; then
    published_conf="$(sed -n 's/^conf=//p' "$ART" | sed -n '1p')"
    [ -z "$published_conf" ] || aconf=$published_conf
  else
    aconf=needs-test
  fi
}

restore(){
  [ "$RESTORED" = 1 ] && return; RESTORED=1
  rm -f "$LYR" "$RDM" 2>/dev/null || :
  _RESTORING=1
  echo amps_switchfinder > /sys/power/wake_unlock 2>/dev/null || :
  trap '' INT TERM HUP
  ( sleep 420; defaults_native 2>/dev/null; sleep 20; echo amps_switchfinder > /sys/power/wake_unlock 2>/dev/null; kill -9 ${MYPID:-$$} 2>/dev/null ) >/dev/null 2>&1 & RWDOG=$!
  if [ "$DID" = 1 ]; then
    log ""; log "===== RESTORING (replaying snapshot to original values) ====="
    defaults_native
    sleep 1
    if plugged 2>/dev/null; then
      fst="$(rd "$BATT/status" | sed -n '1p' | pclean)"
      case "$fst" in
        Charging|Full) :;;
        *) recover_online 45 1 >/dev/null 2>&1
           fst="$(rd "$BATT/status" | sed -n '1p' | pclean)"
           case "$fst" in
             Charging|Full) log "  charging re-onlined after an APSD/AICL re-kick (firmware had dropped to online=0)";;
             *) case "${PRE_ST:-}" in
                  Charging|Full|'') log "  note: charging is not yet reported during scanner recovery (status=$fst). Allow firmware and restarted ACC to settle; if charging stays stopped below your limits, unplug and replug once.";;
                  *) log "  note: status is '$fst', which is what this phone read BEFORE the test started ($PRE_ST) -- matching status alone does not prove the cause. Compare the saved controls and current evidence.";;
                esac ;;
           esac ;;
      esac
    fi
    # All scanner recovery precedes the final replay and policy handoff.
    [ -s "$SNAP" ] && icl_repair
    fail=0; rbfails=
    if [ -s "$SNAP" ]; then
      rpass=0
      while [ $rpass -lt 3 ]; do
        rpass=$((rpass+1))
        while IFS="	" read -r p v; do
          [ -n "$p" ] && [ -n "$v" ] || continue
          ex "$p" || continue
          # Refused unchanged probes need no restore write. A failed write that
          # partially applied still differs and must be replayed.
          rb="$(rd "$p" | sed -n '1p')"
          [ -n "$v" ] && [ "$rb" = "$v" ] && continue
          fw_moved "$p" "$rb" && continue
          wr "$p" "$v" || log "  [restore-write-failed] $p requested=$v"
        done < "$SNAP"
        restore_verify && break
        sleep 1
      done
    else
      restore_verify || :
    fi
    [ -n "${rbmoved:-}" ] && log "  note: the firmware changed$rbmoved itself; AMPS's writes there were refused, so the firmware's value is kept."
    if [ "$fail" -gt 0 ]; then
      log "  ! $fail unresolved saved control(s):${rbfails} -- cause unverified; do not treat this as successful restoration."
    fi
    restore_publish
    _restart_note=
    [ "${ACC_WAS:-0}" != 1 ] || _restart_note="; ACC restart requested"
    if [ "$fail" -gt 0 ]; then
      log "===== restoration incomplete: $fail unresolved readback(s)${_restart_note} ====="
    else
      log "===== full saved controls verified after recovery, before policy handoff${_restart_note} ====="
    fi
    # No scanner control writes or restoration checks after policy takes over.
  fi
  restore_publish
    [ "${ACC_WAS:-0}" = 1 ] && for c in /data/adb/vr25/acc/acca /dev/.vr25/acc/acca acca acc; do command -v "$c" >/dev/null 2>&1 && { acc_to "$c" -D restart >/dev/null 2>&1 || acc_to "$c" --daemon restart >/dev/null 2>&1 || acc_to "$c" -D start >/dev/null 2>&1; break; }; done
    [ "${DJS_WAS:-0}" = 1 ] && for _dc in "${DJS_BIN:-}" /data/adb/vr25/djs/djs /dev/.vr25/djs/djs djs; do [ -n "$_dc" ] && command -v "$_dc" >/dev/null 2>&1 && { acc_to "$_dc" --daemon start >/dev/null 2>&1 || acc_to "$_dc" start >/dev/null 2>&1 || acc_to "$_dc" --daemon restart >/dev/null 2>&1; break; }; done
  rm -f "$RCT" 2>/dev/null || :
  sync 2>/dev/null || :
  chmod 0644 "$OUT" 2>/dev/null
  if command -v am >/dev/null 2>&1; then
    am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d "file://$OUT" >/dev/null 2>&1
    am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d "file://$OUTDIR" >/dev/null 2>&1
  fi
  for _wd in "${WATCHDOG-}" "${RWDOG-}"; do
    [ -n "$_wd" ] || continue
    for _wc in $(pgrep -P "$_wd" 2>/dev/null); do kill -9 "$_wc" 2>/dev/null; done
    kill -9 "$_wd" 2>/dev/null
  done
}
ART_READY=0
rm -f "$ART.tmp" "$ART.final" 2>/dev/null
trap restore EXIT
trap 'restore; trap - EXIT; exit 130' INT TERM HUP
survivor_check
MYPID=$$
echo amps_switchfinder > /sys/power/wake_unlock 2>/dev/null || :
_WLNS="$((MAXSEC + 300))000000000"
echo "amps_switchfinder $_WLNS" > /sys/power/wake_lock 2>/dev/null \
  || echo amps_switchfinder > /sys/power/wake_lock 2>/dev/null || :
( i=0; lim=$(( (MAXSEC + 300) / 5 )); while [ $i -lt $lim ]; do sleep 5; kill -0 "$MYPID" 2>/dev/null || { echo amps_switchfinder > /sys/power/wake_unlock 2>/dev/null; exit 0; }; i=$((i+1)); done; echo amps_switchfinder > /sys/power/wake_unlock 2>/dev/null; kill -TERM "$MYPID" 2>/dev/null ) >/dev/null 2>&1 &
WATCHDOG=$!
rm -f "$STOPF" "$ART" 2>/dev/null
stop_check(){ [ -e "$STOPF" ] && { rm -f "$STOPF" 2>/dev/null; log ""; log "===== CANCELLED by user -- restoring native charging + ACC ====="; exit 130; }; return 0; }
acc_hold_off(){ [ "${ACC_WAS:-0}" = 1 ] && [ -n "${ACC_BIN:-}" ] && acc_to "$ACC_BIN" -D stop >/dev/null 2>&1; return 0; }
q_more(){ [ "${MODE:-quick}" = complete ] && return 0; [ -z "${BYPASS:-}${BYPASS_HELD:-}$(level_flat)" ]; }
have_clean_winner(){
  { [ "${UNKNOWN:-0}" = 1 ] || [ "${WANT_UNPLUG:-0}" = 1 ]; } && return 1
  [ -n "$(level_flat)" ] && return 0
  _hcw_ifs=$IFS; IFS='|'
  for _hw in ${BYPASS_HELD:-} ${CUT:-}; do
    [ -n "$_hw" ] || continue
    case "|${STUCKS:-}|" in *"|$_hw|"*) continue;; esac
    IFS=$_hcw_ifs; return 0
  done
  IFS=$_hcw_ifs; return 1
}

log "############ AMPS v$V - Adaptive Multi-device Probe & Selector -- finds & verifies the safest charge-limit switch for THIS phone ############"
log "collected in report: phone model, soc, android+kernel build, charge-node names/values, charger driver names. no accounts/imei/serial/location."
log "SAFE MODE: every write is snapshotted first and replayed at the end. WRITTEN: the well-known reversible charge switches (ACC's standard enable/suspend set), native %-limits, and unknown vendor nodes that pass the safety deny-list -- that last group is how a switch is found on a phone nobody has scanned before. NEVER WRITTEN: anything matching the deny-list -- bypass/regulator/OTG/PD/fuel-gauge, display, modem, storage, security. Battery protection is never disabled. Anything that took the phone down once is blacklisted and never written again."
_scanmode="Quick"; [ "${MODE:-quick}" = complete ] && _scanmode="Deep"; [ "${WANT_UNPLUG:-0}" = 1 ] && _scanmode="Highest-accuracy (Deep + unplug)"
_scantime="~2-5 min"; [ "$_scanmode" = Deep ] && _scantime="~5-15 min"; case "$_scanmode" in Highest*) _scantime="~10-20 min + unplug prompts";; esac
log "SCAN: $_scanmode   |   AMPS v$V${_AMPSID:+ [$_AMPSID]}   |   $(date '+%Y-%m-%d %H:%M' 2>/dev/null)   |   est. $_scantime"
log "TIME: keep the charger plugged in + the screen on; everything restores automatically at the end. (Deep skips redundant re-grades and re-onlines a dropped charger.)"
log ""
log "==== LAYER 0 - root + battery interface ===="
if [ "$(id -u 2>/dev/null)" != 0 ]; then log "STOP: not root. ACC needs root (Magisk/KernelSU/APatch). Re-run: su -c 'sh ...'"; exit 0; fi
log "root: yes   timeout-guard: $([ "$HAVE_TO" = 1 ] && echo on || echo off)"
_gp(){ getprop "$1" 2>/dev/null; }
_id_pick(){ for _p in $1; do _v=$(_gp "$_p"); [ -n "$_v" ] && { printf '%s' "$_v"; return; }; done; }
SW_BRAND=$(_gp ro.product.manufacturer); SW_MODEL=$(_gp ro.product.model); SW_DEV=$(_gp ro.product.device)
HW_BRAND=$(_id_pick "ro.product.vendor.manufacturer ro.vendor.product.manufacturer ro.product.odm.manufacturer")
HW_MODEL=$(_id_pick "ro.product.vendor.model ro.vendor.product.model ro.product.odm.model")
HW_DEV=$(_id_pick "ro.product.vendor.device ro.vendor.product.device ro.boot.product.hardware.sku")
DT_MODEL=$(tr -d '\000' < /proc/device-tree/model 2>/dev/null || tr -d '\000' < /sys/firmware/devicetree/base/model 2>/dev/null)
CHG_FAMILY=; [ ! -d /sys/class/oplus_chg ] || CHG_FAMILY=oplus
SPOOF=0
[ -z "$HW_MODEL" ] || [ "$HW_MODEL" = "$SW_MODEL" ] || SPOOF=1
[ -z "$HW_BRAND" ] || [ "$HW_BRAND" = "$SW_BRAND" ] || SPOOF=1
if [ "$CHG_FAMILY" = oplus ]; then
  case "$(echo "$SW_BRAND" | tr 'A-Z' 'a-z')" in ''|oppo|realme|oneplus) :;; *) SPOOF=1;; esac
fi
DB_BRAND=$SW_BRAND; DB_DEV=$SW_DEV
if [ "$SPOOF" = 1 ]; then
  [ -z "$HW_BRAND" ] || DB_BRAND=$HW_BRAND
  [ -z "$HW_DEV" ]   || DB_DEV=$HW_DEV
fi
log "device: $SW_BRAND $SW_MODEL ($SW_DEV)"
if [ "$SPOOF" = 1 ]; then
  log "  ! MODEL SPOOF DETECTED -- ro.product.* does not match this hardware. The ROM is reporting a fake model."
  [ -z "$HW_BRAND$HW_MODEL" ] || log "    vendor partition: $HW_BRAND $HW_MODEL${HW_DEV:+ ($HW_DEV)}"
  [ -z "$DT_MODEL" ]          || log "    device tree:      $DT_MODEL"
  [ -z "$CHG_FAMILY" ]        || log "    charger driver:   $CHG_FAMILY family (OPPO / Realme / OnePlus silicon)"
  log "    -> switches are filed under the HARDWARE identity ($DB_BRAND $DB_DEV), not the spoofed name,"
  log "       so this report cannot poison another phone's entry in the DB."
fi
log "soc: $(getprop ro.board.platform 2>/dev/null)/$(getprop ro.hardware 2>/dev/null)  android: $(getprop ro.build.version.release 2>/dev/null)  kernel: $(uname -r 2>/dev/null)"
log "rom: $(getprop ro.build.version.incremental 2>/dev/null)"
BATT=
ex "$PSY/battery/capacity" && [ "$(read1 "$PSY/battery/type")" = Battery ] && BATT="$PSY/battery"
[ -n "$BATT" ] || for b in $PSY/*; do [ "$(read1 "$b/type")" = Battery ] && ex "$b/capacity" && { BATT="$b"; break; }; done
[ -n "$BATT" ] || { ex "$PSY/battery/capacity" && BATT="$PSY/battery"; }
[ -n "$BATT" ] || for b in $PSY/*; do ex "$b/capacity" && { BATT="$b"; break; }; done
[ -n "$BATT" ] || { log "STOP: no battery power_supply at $PSY/*/capacity."; exit 0; }
log "battery supply: $BATT"
CURF="$BATT/current_now"; CURAVG=0; ex "$CURF" || { ex "$BATT/current_avg" && { CURF="$BATT/current_avg"; CURAVG=1; } || CURF=; }
[ -n "$CURF" ] && log "current sensor: $CURF" || warn "no current_now/current_avg -- cannot verify HOLD; results unreliable."
TEMPF=; for tf in "$BATT/temp" "$BATT/batt_temp" "$PSY/bms/temp"; do ex "$tf" && { TEMPF="$tf"; break; }; done
batt_temp(){ local t; [ -n "$TEMPF" ] || { echo 250; return; }
  t="$(san "$(read1 "$TEMPF")")"; _ta="${t#-}"
  case "$_ta" in ''|*[!0-9]*) echo 250; return;; esac
  if [ "$_ta" -ge 1000 ] 2>/dev/null; then t=$(( t / 100 ))
  elif [ "$_ta" -le 60 ] 2>/dev/null; then t=$(( t * 10 )); fi
  echo "$t"; }
MAXTEMP_C=45; TMAX=$(( MAXTEMP_C * 10 ))
[ -n "$TEMPF" ] && log "temp sensor: $TEMPF ($(batt_temp) = $(( $(batt_temp) / 10 )).$(( $(batt_temp) % 10 ))C)" || log "temp sensor: none (temp guard disabled)"
THERMOK=0; [ -n "$TEMPF" ] && THERMOK=1
[ "$THERMOK" = 1 ] || warn "no battery temp sensor -> thermal guard off; tests STILL run (every test write is charge-STOP direction = non-heating, and battery protection is left intact) -- just watch the phone temperature manually."
[ "$CURAVG" = 1 ] && { POLL=10; warn "only current_avg present (slow-moving) -> using longer ${POLL}s polls; a real cut may still read as 'no effect'."; }
VOLTF=; for vf in "$BATT/voltage_now" "$BATT/voltage_avg" "$PSY/bms/voltage_now"; do ex "$vf" && { VOLTF="$vf"; break; }; done
power_mw(){ awk -v v="$1" -v a="$2" 'BEGIN {if (v !~ /^[0-9]+$/ || a !~ /^-?[0-9]+$/ || v < 1000000 || v > 50000000 || a < -100000000 || a > 100000000) {print "n/a"; exit} if (a < 0) a=-a; printf "%.0f\n",int(v*a/1000000000)}'; }
voltage_uv(){ local v; v="$(rd "$1")"; case "$v" in +*) v=${v#+};; esac; case "$v" in ''|*[!0-9]*) echo 0; return;; esac; [ "${#v}" -le 32 ] || { echo 0; return; }; v="$(san "$v")"; [ "${#v}" -le 8 ] || { echo 0; return; }; [ "$v" -ge 100000 ] || v=$((v * 1000)); if [ "$v" -ge 1000000 ] && [ "$v" -le 50000000 ]; then echo "$v"; else echo 0; fi; }
voltage_mv(){ local v; v="$(voltage_uv "$1")"; echo $((v / 1000)); }

vmv(){ local va vb vc; [ -n "$VOLTF" ] || { echo 0; return; }
  va="$(voltage_mv "$VOLTF")"; vb="$(voltage_mv "$VOLTF")"; vc="$(voltage_mv "$VOLTF")"
  [ "$va" -gt 0 ] && [ "$vb" -gt 0 ] && [ "$vc" -gt 0 ] && med3 "$va" "$vb" "$vc" || echo 0; }
chg_type(){ rd "$BATT/charge_type" | sed -n '1p' | pclean; }
ctype_charging(){ case "$1" in ''|0|1|N/A|n/a|None|none|Unknown|unknown|Not*|not*) echo 0;; *) echo 1;; esac; }
inp_online(){ local pv; online_now && echo 1 || echo 0; }
proof_available(){
  [ "$(read_st)" = Charging ] && return 0
  ex "$BATT/charge_type" && [ "$(ctype_charging "$(chg_type)")" = 1 ] && return 0
  case "$(input_sample)" in flowing\ *) return 0;; esac
  [ "${VRISE:-0}" = 1 ] && return 0
  return 1; }
[ -n "$VOLTF" ] && log "voltage sensor: $VOLTF"

online_f(){ local d o; for o in $PSY/*/online; do ex "$o" || continue
  d="$(basename "$(dirname "$o")")"
  case "$d" in battery|*battery*) continue;; esac
  case "$d" in usb|*usb*|ac|dc|mains|main-charger|mainchg|pc_port|wireless|smb*|*ucsi*|*chg*|*charger*|*glink*|*tcpm*|*tcpc*|*pd*|*source*|*wls*|*dcin*|*adapter*|*pogo*|*dock*) printf '%s\n' "$o";; esac; done; }
online_now(){
  local any o ov
  any=0
  for o in $(online_f); do
    any=1
    ov="$(rd "$o" | sed -n '1p' | tr -cd 0-9)"
    [ -n "$ov" ] && [ "$ov" -gt 0 ] 2>/dev/null && return 0
  done
  if [ "$any" = 1 ]; then return 1; fi
  for o in $PSY/usb/online $PSY/ac/online; do
    ov="$(rd "$o" | sed -n '1p' | tr -cd 0-9)"
    [ -n "$ov" ] && [ "$ov" -gt 0 ] 2>/dev/null && return 0
  done
  return 1
}
present_now(){
  local d i pv seen _tc _tp
  seen=0
  for i in $PSY/*/present; do
    ex "$i" || continue
    d="$(basename "$(dirname "$i")")"
    case "$d" in battery|*battery*) continue;; esac
    case "$d" in
      usb|*usb*|ac|dc|mains|main-charger|mainchg|pc_port|wireless|smb*|*ucsi*|*chg*|*charger*|*glink*|*tcpm*|*tcpc*|*pd*|*source*|*wls*|*dcin*|*adapter*|*pogo*|*dock*) : ;;
      *) continue ;;
    esac
    # This manager's PRESENT is charger-chip existence; ONLINE carries attachment.
    if [ "$d" = mtk-master-charger ]; then
      pv="$(rd "$PSY/$d/online" | sed -n '1p')"
      case "$pv" in 0|1) seen=1; continue;; esac
    fi
    pv="$(rd "$i" | sed -n '1p' | tr -cd 0-9)"
    # A Type-C partner decides attachment once ACC has seen one as a sink with the supply online
    # (its .typec-ok marker): voltage_now latched 5018 unplugged on duchamp, and a partner the phone
    # powers (OTG, power_role [source]) is no charger. Without the marker the 0V rule below stands.
    if [ "$pv" = 1 ] && [ "$d" != wireless ] && [ -f "${TYPEC_OK:-/dev/.vr25/acc/.typec-ok}" ] && [ "$(rd "$PSY/$d/online" | sed -n '1p')" != 1 ]; then
      _tc=
      for _tp in "${TYPEC:-/sys/class/typec}"/port[0-9]*; do
        case "${_tp##*/}" in *-*) continue;; esac
        [ -e "$_tp" ] || continue
        _tc=none
        [ -e "$_tp-partner" ] || continue
        case "$(rd "$_tp/power_role" | sed -n '1p')" in *"[source]"*) ;; *sink*) _tc=sink; break;; esac
      done
      case "$_tc" in sink) return 0;; none) seen=1; continue;; esac
    fi
    # PRESENT=1 beside no input and exactly 0V is the chip, not a cable (duchamp unplugged).
    # An input cut keeps VBUS, so a cut phone still reads plugged.
    if [ "$pv" = 1 ] && [ "$(rd "$PSY/$d/online" | sed -n '1p')" != 1 ] && [ "$(rd "$PSY/$d/voltage_now" | sed -n '1p')" = 0 ]; then
      seen=1; continue
    fi
    case "$pv" in 1) return 0;; 0) seen=1;; esac
  done
  online_now && return 0
  case "$(input_sample)" in flowing\ *) return 0;; esac
  # A stale status word cannot overrule explicit external-supply absence.
  for i in $(online_f); do
    pv="$(rd "$i" | sed -n '1p')"
    case "$pv" in 0) seen=1;; esac
  done
  [ "$seen" = 0 ] || return 1
  case "$(read_st)" in Charging|charging|Full|full) return 0;; esac
  return 1
}
plugged(){ present_now; }
chgin_node(){ local n; for _d in "$PSY"/*; do
    [ -r "$_d/online" ] && [ "$(rd1 "$_d/online")" = 1 ] || continue
    case "$(rd1 "$_d/type")" in [Bb]attery|BMS|bms) continue;; esac
    for n in "$_d/input_current_now" "$_d/current_now"; do ex "$n" && { printf '%s' "$n"; return; }; done
  done
  for n in $PSY/usb/input_current_now $PSY/usb/current_now $PSY/main-charger/current_now $PSY/dc/current_now $PSY/wireless/current_now; do ex "$n" && { printf '%s' "$n"; return; }; done
  for n in $PSY/*/input_current_now; do ex "$n" && { printf '%s' "$n"; return; }; done; }
CHGIN="$(chgin_node)"

med_cur(){ local x y z; [ -n "$CURF" ] || { echo 0; return; }
  x="$(rd_current "$CURF")"; y="$(rd_current "$CURF")"; z="$(rd_current "$CURF")";
  [ -n "$x" ] && [ -n "$y" ] && [ -n "$z" ] || { echo unknown; return; }; med3 "$x" "$y" "$z"; }
cur_blind(){ [ -z "${CURF:-}" ] || [ "${CUR_FROZEN:-0}" = 1 ] || [ "${CUR_UNIT:-}" = unknown ]; }

log ""
# Live probes
log "==== LAYER 1 - baseline ===="
CAP="$(san "$(read1 $BATT/capacity)")"; [ "$CAP" -gt 0 ] 2>/dev/null || CAP=100
ST="$(rd $BATT/status | sed -n '1p' | pclean)"
P0=no; plugged && P0=yes
log "capacity: ${CAP}%   status: ${ST:-?}   plugged: $P0   charger-in node: ${CHGIN:-none}"
[ "$CAP" -ge 100 ] && warn "battery FULL -- discharge to 40-80% and re-run."
[ "$CAP" -ge 95 ] && [ "$CAP" -lt 100 ] && warn "battery ${CAP}% -- little headroom; 40-80% gives cleaner active tests."
if [ "$P0" = no ]; then
  log ""
  log "  >>> PLEASE PLUG THE CHARGER IN NOW <<<"
  log "  (a wall charger is best. I'll wait and continue the moment you plug in...)"
  i=0
  while [ "$i" -lt 120 ]; do
    if plugged; then P0=yes; break; fi
    sleep 2; i=$(( i+2 ))
    [ "$(( i % 10 ))" = 0 ] && log "  ...still waiting for charger (${i}s)... plug it in."
  done
  if [ "$P0" = yes ]; then log "  charger detected -- thank you! continuing."
  else warn "no charger after ${i}s -- continuing, but the real charge tests will be SKIPPED. Plug in and run again for a full result."; fi
fi

log ""
GATE_TEMP_C="$(( $(batt_temp) / 10 ))"
GATE_MSG=
if   [ "$CAP" -ge 85 ] 2>/dev/null; then GATE_MSG="Battery is ${CAP}% -- too high for a clean test. There is no charging headroom left, so every switch looks like it does nothing. Discharge to 40-80% and run the test again."
elif [ "$CAP" -lt 15 ] 2>/dev/null; then GATE_MSG="Battery is ${CAP}% -- too low; the brief stop/drain tests need a little headroom. Charge to ~20% or more (30-80% is ideal) and run again."
elif [ "$GATE_TEMP_C" -ge "$MAXTEMP_C" ] 2>/dev/null; then GATE_MSG="Battery is ${GATE_TEMP_C}C -- at/above the ${MAXTEMP_C}C ceiling. Heat makes the firmware throttle charging on its own and can fake a 'working switch'. Let the phone cool below ${MAXTEMP_C}C and run the test again."
fi
if [ -n "$GATE_MSG" ]; then
  warn "PRECONDITION not met: $GATE_MSG"
  _gvc="$(getprop ro.product.device 2>/dev/null)"; _gvs="$(getprop ro.board.platform 2>/dev/null)"
  { printf 'schema=1\nresult=precondition\nreason=%s\ncapacity=%s\ntemp_c=%s\ndevice=%s\nsoc=%s\nscript=acc-compat\ntester_version=%s\nok=0\n' \
      "$GATE_MSG" "$CAP" "$GATE_TEMP_C" "$_gvc" "$_gvs" "$V"; } > "${ART}.tmp" 2>/dev/null
  { [ -s "${ART}.tmp" ] && mv -f "${ART}.tmp" "$ART" 2>/dev/null && chmod 0644 "$ART" 2>/dev/null; } || rm -f "${ART}.tmp" 2>/dev/null
  log ""; log "===== STOPPED: precondition not met. Nothing was changed; ACC is still running. ====="
  exit 3
fi
[ "$CAP" -ge 80 ] && [ "$CAP" -lt 85 ] && warn "battery ${CAP}% is a little high -- 40-75% gives the clearest result. Continuing."
if [ "$CAP" -ge 15 ] && [ "$CAP" -lt 30 ] 2>/dev/null; then
  if plugged; then
    warn "battery ${CAP}% is low -- you're plugged in so charging offsets the short drain tests, but 30-80% gives the cleanest result. Continuing."
  else
    warn "battery ${CAP}% is low and there is NO charger attached -- the drain tests have nothing offsetting them. Plug in, or charge to 30-80% and re-run, for a result worth trusting."
  fi
fi
[ "$GATE_TEMP_C" -ge 35 ] && [ "$GATE_TEMP_C" -lt "$MAXTEMP_C" ] && warn "battery ${GATE_TEMP_C}C is warm (under the ${MAXTEMP_C}C ceiling) -- cooler is better; any firmware thermal-throttle here is still classified THROTTLE (not a real switch) by the verify step. Continuing."
log "==== LAYER 2 - stop ACC + reset to NATIVE charging (honest baseline) ===="
ACC_WAS=0; ACC_BIN=; DJS_WAS=0; DJS_BIN=; ACCV=; ST_POL=; ST_POL_SRC=; ST_UNIT=; ST_TRUST=; POLARITY=normal; POL_SRC=
for c in /data/adb/vr25/acc/acca /dev/.vr25/acc/acca acca acc; do
  command -v "$c" >/dev/null 2>&1 || continue
  ACCV="$(acc_to "$c" --version 2>/dev/null | sed -n '1p')"; [ -n "$ACCV" ] || continue
  ACC_BIN="$c"
  # Installed is not the same as running. Preserve a deliberately stopped daemon.
  acc_to "$c" -D >/dev/null 2>&1; _acc_running=$?
  case "$_acc_running" in
    0) ACC_WAS=1;;
    9) ACC_WAS=0;;
    *) log "  ! ACC running state unavailable; stopping before any control probes"; exit 1;;
  esac
  _accst="$(acc_to "$c" --state 2>/dev/null)"
  ST_POL="$(printf '%s' "$_accst"  | grep -oE '"polarity":"[a-z]+"'        | sed 's/.*://; s/"//g')"
  ST_POL_SRC="$(printf '%s' "$_accst" | grep -oE '"polaritySource":"[a-z]+"' | sed 's/.*://; s/"//g')"
  ST_UNIT="$(printf '%s' "$_accst" | grep -oE '"currentUnits":"[a-zA-Z]+"' | sed 's/.*://; s/"//g')"
  ST_TRUST="$(printf '%s' "$_accst"| grep -oE '"statusTrust":"[a-z]+"'     | sed 's/.*://; s/"//g')"
  acc_to "$c" -D stop >/dev/null 2>&1 || acc_to "$c" --daemon stop >/dev/null 2>&1
  break
done
for _dc in /data/adb/vr25/djs/djs /dev/.vr25/djs/djs djs; do
  command -v "$_dc" >/dev/null 2>&1 || continue
  acc_to "$_dc" --daemon stop >/dev/null 2>&1 || acc_to "$_dc" stop >/dev/null 2>&1
  DJS_WAS=1; DJS_BIN="$_dc"; break
done
[ "$DJS_WAS" = 1 ] && log "  DJS scheduler paused for the test window (will be restored at the end)"
log "ACC installed: ${ACCV:-no}"
PRE_SUSP="$(rd $BATT/input_suspend | sed -n '1p' | pclean)"
PRE_ST="$(rd $BATT/status | sed -n '1p' | pclean)"
PRE_RESUME="$(sed -n 's/^capacity=(//p' /data/adb/vr25/acc-data/config.txt 2>/dev/null | sed -n '1p' | cut -d' ' -f3 | tr -cd '0-9')"
log "pre-test input_suspend: ${PRE_SUSP:-na}  status: ${PRE_ST:-na}"
DID=1
defaults_native
_accsw="$(grep -m1 '^chargingSwitch=' /data/adb/vr25/acc-data/config.txt 2>/dev/null | sed -e 's/^chargingSwitch=(//' -e 's/).*$//' -e 's/ *--$//')"
if [ -n "$_accsw" ]; then
  set -f; set -- $_accsw; set +f
  while [ "$#" -ge 3 ]; do
    for _pf in $1; do ex "$_pf" && { snap_add "$_pf"; wr "$_pf" "$2"; }; done
    shift 3
  done
  [ "$#" -ge 2 ] && for _pf in $1; do ex "$_pf" && { snap_add "$_pf"; wr "$_pf" "$2"; }; done
fi
sleep $SETTLE

log ""
stop_check; acc_hold_off
log "==== LAYER 3 - current sign + unit auto-learn (ACC method) ===="
P1=no; plugged && P1=yes
ST="$(rd $BATT/status | sed -n '1p' | pclean)"
CUR_UNIT="$(node_unit "$CURF")"; CHGIN_UNIT="$(node_unit "$CHGIN")"
UNIT=uA; THR=50000; IDLE=10000
: > "$BK/input-baseline"
INPUT_BASELINE=1 input_sample >/dev/null
log "  sensor units: battery=$CUR_UNIT input=$CHGIN_UNIT; comparisons normalized to uA"
[ "$CUR_UNIT" != unknown ] || warn "battery current unit is ambiguous; using BLIND verification. Set AMPS_CURRENT_UNIT=mA or uA only after checking this sensor's driver."
[ -z "$CHGIN" ] || [ "$CHGIN_UNIT" != unknown ] || warn "initial input sensor unit is ambiguous; live probes recheck eligible input sensors (AMPS_INPUT_UNIT=mA or uA can specify this sensor)."
RAW=0; CUR_FROZEN=0
_cc0="$(counter_value "$BATT/charge_counter")"
if [ -n "$CURF" ]; then
  cb1="$(rd_current "$CURF")" || { cb1=0; CUR_UNIT=unknown; }; sleep 1
  cb2="$(rd_current "$CURF")" || { cb2=0; CUR_UNIT=unknown; }; sleep 1
  cb3="$(rd_current "$CURF")" || { cb3=0; CUR_UNIT=unknown; }; sleep 1
  cb4="$(rd_current "$CURF")" || { cb4=0; CUR_UNIT=unknown; }; sleep 1
  cb5="$(rd_current "$CURF")" || { cb5=0; CUR_UNIT=unknown; }; sleep 1
  cb6="$(rd_current "$CURF")" || { cb6=0; CUR_UNIT=unknown; }
  RAW="$(med3 "$cb2" "$cb4" "$cb6")"
  clo="$cb1"; chi="$cb1"
  for cq in "$cb2" "$cb3" "$cb4" "$cb5" "$cb6"; do
    [ "$cq" -lt "$clo" ] 2>/dev/null && clo="$cq"
    [ "$cq" -gt "$chi" ] 2>/dev/null && chi="$cq"
  done
  cspread=$(( chi - clo )); [ "$cspread" -lt 0 ] && cspread=$(( 0 - cspread ))
  [ "$cspread" -eq 0 ] && CUR_FROZEN=1
fi
ABSB="$(abs "$RAW")"
SIGN_UNSTABLE=0
if [ -n "$CURF" ]; then
  _sgp=0; _sgn=0
  for cq in "$cb1" "$cb2" "$cb3" "$cb4" "$cb5" "$cb6"; do
    [ "$cq" -gt "$IDLE" ] 2>/dev/null && _sgp=$((_sgp+1))
    [ "$cq" -lt "-${IDLE}" ] 2>/dev/null && _sgn=$((_sgn+1))
  done
  [ "$_sgp" -ge 2 ] && [ "$_sgn" -ge 2 ] && SIGN_UNSTABLE=1
fi
AST=""
if command -v dumpsys >/dev/null 2>&1; then
  astn="$(dumpsys battery 2>/dev/null | sed -n 's/^ *status: *//p' | sed -n '1p' | tr -cd '0-9')"
  case "$astn" in 1) AST=Unknown;; 2) AST=Charging;; 3) AST=Discharging;; 4) AST="Not charging";; 5) AST=Full;; esac
fi
EFFST="$ST"
case "$EFFST" in ''|Unknown|unknown) EFFST="$AST";; esac
CS="$(sgn "$RAW")"; _gt=0; [ "$ABSB" -gt "$THR" ] 2>/dev/null && _gt=1
_lc="$(learn_chgdir "$EFFST" "$CS" "$_gt")"; CHGDIR="${_lc%% *}"; SIGN_CONF="${_lc##* }"; POL_SRC=bootstrap
_status_sign=0
case "$EFFST" in Charging|charging|Discharging|discharging|"Not charging"|"not charging") _status_sign=$_gt;; esac
_cc1="$(counter_value "$BATT/charge_counter")"
SIGN_MODE_DEP=0
if [ -n "$_cc0" ] && [ -n "$_cc1" ] && present_now; then
  _ccd=$(( _cc1 - _cc0 ))
  if [ "$_ccd" -ge 150 ] 2>/dev/null && [ "$_ccd" -le 300000 ] 2>/dev/null && [ "${SIGN_UNSTABLE:-0}" = 0 ]; then
    if [ "${_sgp:-0}" -ge 3 ] && [ "${_sgn:-0}" -le 1 ]; then CHGDIR=p; SIGN_CONF=high; POL_SRC=cc-physics
    elif [ "${_sgn:-0}" -ge 3 ] && [ "${_sgp:-0}" -le 1 ]; then CHGDIR=n; SIGN_CONF=high; POL_SRC=cc-physics; fi
  fi
fi
POL_CONFLICT=0
if [ -n "$ST_POL" ]; then
  _sp=
  # Another status-derived guess is not independent polarity evidence.
  [ "$ST_POL_SRC" != learned ] || _sp="$(acca_sign "$ST_POL")"
  if [ -n "$_sp" ] && [ "${SIGN_UNSTABLE:-0}" = 1 ] && [ "$(pol_conflict "$_sp" "$CHGDIR" "$_gt" "$SIGN_CONF")" = 1 ]; then
    POL_CONFLICT=1
    warn "polarity CONFLICT: acca --state says $ST_POL but live samples flip sign within the read window (chg-sign=$CHGDIR) -- the current sign is unreliable on this phone (oplus/MTK latch it per charge session), so a single-sample polarity can mis-read working switches as 'no effect' -> verifying BLIND (status/charge_type/voltage), which is sign-independent."
  elif [ -n "$_sp" ] && [ "$POL_SRC" = cc-physics ] && [ "$_sp" != "$CHGDIR" ]; then
    SIGN_MODE_DEP=1
    warn "sign is MODE-DEPENDENT on this phone: the coulomb-proven charge sign this session (chg-sign=$CHGDIR) contradicts ACC's learned polarity ($ST_POL). Dual-path PMICs flip the current sign with the charge contract (5V vs 9V). Verdicts below are valid for THIS session's mode; runtime ACC arbitrates by coulomb slope, so daily behavior stays correct."
  elif [ -n "$_sp" ] && [ "$SIGN_CONF" != high ] && [ "$_status_sign" = 0 ]; then
    CHGDIR="$_sp"; SIGN_CONF=high; POL_SRC="acca-state:$ST_POL"
  fi
fi
POLARITY=normal; [ "$CHGDIR" = n ] && POLARITY=inverted
log "  charge-direction: chg-sign=$CHGDIR polarity=$POLARITY conf=$SIGN_CONF src=$POL_SRC unit=$UNIT thr=$THR"
WEAK_CHARGER=0; SS_CONFLICT=0; _bp=0; present_now && _bp=1; _bo=0; online_now && _bo=1
_bcur="$(med_cur)"; _bcap="$(san "$(rd $BATT/capacity | sed -n '1p')")"
_base_pol="$POLARITY"
[ "${POL_CONFLICT:-0}" = 1 ] && [ -n "${_sp:-}" ] && case "$_sp" in n) _base_pol=inverted;; p) _base_pol=normal;; esac
BASE_STATE="$(classify_state "$_bp" "$_bo" "$_bcur" "$_base_pol" "$IDLE")"
_bss="$(base_state_safe "$BASE_STATE" "$(read_st)")"
[ "$_bss" != "$BASE_STATE" ] && { warn "current SIGN vs charger STATUS disagree (signed baseline=$BASE_STATE but status=$(read_st)) -- the current sign is unreliable on this phone; trusting status=CHARGING and verifying BLIND."; BASE_STATE="$_bss"; SIGN_CONF=low; SS_CONFLICT=1; }
if cur_blind && [ "$_bp" = 1 ]; then
  _bst="$(read_st)"
  _bwhy="this kernel publishes no current_now or current_avg"
  [ -n "${CURF:-}" ] && _bwhy="the current sensor is frozen (identical across every read)"
  [ "${CUR_UNIT:-}" = unknown ] && _bwhy="the current sensor unit is ambiguous"
  case "$_bst" in
    Charging|charging|Full|full)
      BASE_STATE=CHARGING
      warn "no usable current reading -- $_bwhy. The baseline is taken from the charging status ($_bst) instead, and the switch tests will be verified BLIND (status, charge type and voltage). This is NOT a charger fault and needs no replug." ;;
    *)
      warn "no usable current reading -- $_bwhy, and the status reads '$_bst'. Trying a native reset before giving up; the verdicts, if any, will be BLIND." ;;
  esac
fi
if [ "$_bp" = 1 ] && [ "${_bcap:-0}" -lt 95 ] 2>/dev/null; then
  case "$BASE_STATE" in
    CHARGING) ;;
    DRAIN|DISCHARGING) WEAK_CHARGER=1; warn "WEAK CHARGER: plugged at ${_bcap}% but the native baseline is $BASE_STATE (current=$_bcur $UNIT). The source can't outpace the load -- use a stronger wall charger or the switch verdicts below may be wrong.";;
    BYPASS|STANDBY) WEAK_CHARGER=1; warn "WEAK CHARGER: plugged at ${_bcap}% but the native baseline is $BASE_STATE (battery not gaining charge) -- charger may be weak or the battery near full; switch verdicts may be unreliable.";;
  esac
fi
log "  baseline (native, no switch): $BASE_STATE at ${_bcap}% weak_charger=$WEAK_CHARGER"
if [ "$_bp" = 1 ] && [ "${_bcap:-0}" -lt 95 ] 2>/dev/null && [ "$BASE_STATE" != CHARGING ]; then
  log "  not natively charging ($BASE_STATE) while plugged -- forcing a super-native charging baseline..."
  _sni=0
  while [ "$_sni" -lt 3 ]; do
    defaults_native
    for _n in $PSY/usb/apsd_rerun /sys/class/qcom-battery/apsd_rerun $BATT/rerun_aicl /sys/class/qcom-battery/rerun_aicl; do ex "$_n" && wr "$_n" 1; done
    sleep 5; stop_check; acc_hold_off
    _bp=0; present_now && _bp=1; _bo=0; online_now && _bo=1; _bcur="$(med_cur)"
    BASE_STATE="$(classify_state "$_bp" "$_bo" "$_bcur" "$POLARITY" "$IDLE")"
    if [ "$BASE_STATE" != CHARGING ] && cur_blind; then
      case "$(read_st)" in
        Charging|charging|Full|full)
          BASE_STATE=CHARGING
          log "  (no usable current sensor -- charging status '$(read_st)' accepted as the baseline)" ;;
      esac
    fi
    [ "$BASE_STATE" = CHARGING ] && break
    [ "$_bp" = 1 ] || break
    _sni=$((_sni+1))
  done
  if [ "$BASE_STATE" = CHARGING ]; then
    WEAK_CHARGER=0; log "  super-native OK -- native charging re-established (baseline=$BASE_STATE)."
    WARN="$(printf '%s\n' "$WARN" | grep -v 'WEAK CHARGER: plugged at')"
  elif present_now && { [ "${POL_CONFLICT:-0}" = 1 ] || [ "${SS_CONFLICT:-0}" = 1 ]; }; then
    WEAK_CHARGER=1; SIGN_CONF=low
    warn "baseline still reads $BASE_STATE, but the current SIGN is unreliable on this phone (it flips per charge session) -- a 'DRAIN' here can be a flipped-sign CHARGING. NOT stopping; proceeding with BLIND verification (status/voltage). For a current-anchored result re-run Highest-accuracy (--unplug)."
  elif present_now; then
    if cur_blind; then
      warn "could NOT establish a charging baseline, and this phone has no usable current reading to check it with. If the battery IS gaining charge, this is a reporting gap in the ROM rather than a charger fault; re-run once the status reads Charging. Stopping so the result is not built on a baseline nothing could measure."
    else
    warn "could NOT reach native charging (baseline=$BASE_STATE). Charging could not be verified; check sensor units, charging policy, temperature and charger connection before retrying. Stopping so the result is not built on a dead baseline."
    fi
    _snd="$(getprop ro.product.device 2>/dev/null)"
    { printf 'schema=1\nresult=precondition\nreason=could not reach native charging (baseline=%s) -- check telemetry, charging policy and charger connection\ncapacity=%s\ndevice=%s\nscript=acc-compat\ntester_version=%s\nok=0\n' "$BASE_STATE" "${_bcap:-?}" "$_snd" "$V"; } > "${ART}.tmp" 2>/dev/null
    { [ -s "${ART}.tmp" ] && mv -f "${ART}.tmp" "$ART" 2>/dev/null && chmod 0644 "$ART" 2>/dev/null; } || rm -f "${ART}.tmp" 2>/dev/null
    log ""; log "  -- read-only candidate switches (paste back; even without a live baseline we can map them) --"
    for _cd in $DDIRS; do ex "$_cd" || continue
      for _cf in $( { if [ "$HAVE_TO" = 1 ]; then timeout "$TO" find -L "$_cd" -maxdepth 4 -type f 2>/dev/null; else find -L "$_cd" -maxdepth 4 -type f 2>/dev/null; fi; } | sed -n '1,200p' ); do
        printf '%s' "$_cf" | grep -Eiq "$DENY_RE" && continue
        printf '%s' "$_cf" | grep -Eqi "$NAME_RE" || continue
        [ -w "$_cf" ] || continue
        _cv="$(rd "$_cf" | sed -n '1p' | pclean | cut -c1-24)"
        bool_like "$_cv" && log "    [RW bool] $_cf = $_cv"
      done
    done
    log ""; log "===== STOPPED: charging baseline unconfirmed. Candidates above have not been verified by this run. ====="
    exit 3
  fi
fi
if [ "${PROBE:-}" = 1 ]; then
  log ""; log "==== PROBE (v5.5 polarity/state, no switch test) ===="
  log "  present=$_bp online=$_bo current=$_bcur unit=$UNIT idle_thr=$IDLE"
  log "  polarity=$POLARITY chg-sign=$CHGDIR conf=$SIGN_CONF src=$POL_SRC"
  log "  classify_state -> $BASE_STATE   weak_charger=$WEAK_CHARGER"
  [ -n "$ST_POL" ] && log "  acca --state: polarity=$ST_POL units=$ST_UNIT trust=$ST_TRUST"
  defaults_native
  [ "${ACC_WAS:-0}" = 1 ] && for c in /data/adb/vr25/acc/acca /dev/.vr25/acc/acca acca acc; do command -v "$c" >/dev/null 2>&1 && { acc_to "$c" -D restart >/dev/null 2>&1 || acc_to "$c" -D start >/dev/null 2>&1; break; }; done
  exit 0
fi
[ "$ABSB" -gt 0 ] 2>/dev/null || ABSB=1
HALF=$(( ABSB/2 )); [ "$HALF" -gt 0 ] || HALF=1
NEAR=$(( ABSB - ABSB/8 )); [ "$NEAR" -gt 0 ] || NEAR=1
CTYPE0="$(chg_type)"
if [ -n "$VOLTF" ]; then
  vlo=; vhi=; vi=0
  while [ "$vi" -lt 6 ]; do
    vv="$(vmv)"
    [ -n "$vlo" ] || { vlo="$vv"; vhi="$vv"; }
    [ "$vv" -lt "$vlo" ] 2>/dev/null && vlo="$vv"
    [ "$vv" -gt "$vhi" ] 2>/dev/null && vhi="$vv"
    sleep 1; vi=$((vi+1))
  done
  V0="$vhi"; VNOISE=$(( vhi - vlo )); VDROP=$(( VNOISE + 25 )); [ "$VDROP" -ge 25 ] || VDROP=25
  VRISE=0; [ "$VNOISE" -ge 8 ] 2>/dev/null && VRISE=1
fi
CUR_USABLE=1
cur_blind && CUR_USABLE=0
[ "$CUR_FROZEN" = 1 ] && CUR_USABLE=0
[ "$ABSB" -le "$THR" ] 2>/dev/null && CUR_USABLE=0
[ "${POL_CONFLICT:-0}" = 1 ] && CUR_USABLE=0
[ "${SIGN_UNSTABLE:-0}" = 1 ] && CUR_USABLE=0
[ "${SS_CONFLICT:-0}" = 1 ] && CUR_USABLE=0
log "native: plugged=$P1 current=$RAW |abs|=$ABSB unit=$UNIT charge-sign=$CHGDIR(conf=$SIGN_CONF) status=$ST$([ "$CUR_FROZEN" = 1 ] && echo "  [FROZEN: identical across 6 reads]")"
[ -n "$VOLTF" ] && log "voltage: V0=${V0}mV baseline (noise +/-${VNOISE}mV, blind cut-threshold ${VDROP}mV, rising=$VRISE); charge_type=${CTYPE0:-na}"
if [ "$P1" = no ]; then warn "still NOT plugged after reset -> active hold-tests SKIPPED."; ACTIVE=0; fi
[ "$CAP" -ge 95 ] && { warn "near-full -> active hold-tests SKIPPED."; ACTIVE=0; }
if [ "$ACTIVE" = 1 ] && [ "$CUR_USABLE" = 0 ]; then
  if proof_available; then
    BLINDV=1; PROOF="status+charge_type+voltage"
    if [ "$CUR_FROZEN" = 1 ]; then warn "current sensor FROZEN (pinned at $RAW $UNIT, zero variance) -> switching to BLIND verification: charging-state + charge_type + voltage. This ROM's current_now is a stub; the active tests still run."
    elif [ -z "$CURF" ]; then warn "no current sensor -> BLIND verification (charging-state + charge_type + voltage)."
    elif [ "${POL_CONFLICT:-0}" = 1 ] || [ "${SIGN_UNSTABLE:-0}" = 1 ] || [ "${SS_CONFLICT:-0}" = 1 ]; then warn "current SIGN is unreliable on this phone (it flips/latches per charge session) -> BLIND verification (status/charge_type/voltage), which is sign-independent. This is the ACCURATE path here: a flipping sign would otherwise read working switches as 'no effect'."
    else warn "charge current below measurable threshold ($RAW $UNIT) -> BLIND verification (charging-state + charge_type + voltage). For a current-level proof use a stronger charger at 40-80%."
    fi
    log "  BLIND mode: a switch 'holds' if it flips status off Charging (or charge_type to N/A, or sags voltage >=${VDROP}mV) AND reverts when re-enabled."
  else
    warn "current unmeasurable AND no charging-state/voltage signal (charger looks already idle) -> active hold-tests SKIPPED. Plug a stronger charger at 40-80% and retry."
    ACTIVE=0
  fi
fi
[ "$ACTIVE" = 1 ] && [ "$CUR_USABLE" = 1 ] && [ "$SIGN_CONF" != high ] && warn "charge sign/unit confidence not high -> using status+charge_type+voltage as corroboration."

bcharge(){
  bs="$(read_st)"
  st_notchg "$bs" && { echo 0; return; }
  if ex "$BATT/charge_type"; then bct="$(chg_type)"; [ "$(ctype_charging "$bct")" = 0 ] && [ "$(ctype_charging "$CTYPE0")" = 1 ] && { echo 0; return; }; fi
  if [ -n "$VOLTF" ] && [ "$V0" -gt 0 ] 2>/dev/null; then bv="$(vmv)"; bd=$(( V0 - bv )); [ "$bv" -gt 0 ] && [ "$bd" -ge "$VDROP" ] 2>/dev/null && { echo 0; return; }; fi
  echo 1; }
chg_now(){ if [ "$BLINDV" = 1 ]; then bcharge; else cc="$(med_cur)"
    case "$cc" in unknown|'') echo 0; return;; esac
    { [ "$(is_charging "$cc")" = 1 ] || { [ "${CUR_USABLE:-1}" = 0 ] && [ "$(read_st)" = Charging ]; }; } && echo 1 || echo 0; fi; }
resume_desc(){ if [ "$BLINDV" = 1 ]; then printf 'status=%s %smV' "$(read_st)" "$(vmv)"; else med_cur; fi; }

reset_native_verify(){
  defaults_native
  online_now || recover_online 20 1 >/dev/null 2>&1
  _rnv=0
  while [ "$_rnv" -lt 18 ]; do
    [ "$(chg_now)" = 1 ] && return 0
    stop_check
    [ "$_rnv" = 8 ] && { defaults_native; recover_online 14 1 >/dev/null 2>&1; }
    sleep 2; _rnv=$((_rnv+2))
  done
  [ "$(chg_now)" = 1 ]
}

gate(){
  local gc gi gm gt ht
  [ "$SKIPALL" = 0 ] || return 1
  [ "$ACTIVE" = 1 ] || return 1
  if [ -n "$TEMPF" ]; then
    ht=0
    while [ "$(batt_temp)" -ge "$TMAX" ] 2>/dev/null; do
      [ "$ht" = 0 ] && log "  ! battery $(( $(batt_temp) / 10 ))C (>=${MAXTEMP_C}C) -- pausing live tests until it cools..."
      sleep 10; ht=$((ht+10))
      [ "$ht" -ge 60 ] && { warn "battery stayed >=${MAXTEMP_C}C -- live test skipped for safety"; return 1; }
    done
  fi
  if ! plugged; then
    gw=30; _ldp="${LASTW_P:-}"
    if [ -n "$_ldp" ]; then
      log "  ! the charger went offline right after testing $LASTW_L"
      log "  >>> PUT THE CHARGER BACK: lift the phone off the wireless pad and set it down again, or unplug and replug the cable (waiting up to 60s)..."
      gw=60
    else
      log "  ! charger OFFLINE -- waiting up to 30s for re-plug..."
    fi
    LASTW_P=
    gi=0; while [ "$gi" -lt "$gw" ]; do sleep 2; gi=$((gi+2)); plugged && break; done
    plugged || { warn "charger unplugged mid-run -- remaining live tests skipped"; SKIPALL=1; return 1; }
    if [ -n "$_ldp" ]; then
      printf '%s\n' "$_ldp" >> "$BK/dead" 2>/dev/null
      LINKDROP="${LINKDROP:+$LINKDROP }$_ldp"
      log "  -> $LASTW_L drops the charger link (a wireless pad stops), so it is not usable and is not tested again"
    fi
  fi
  LASTW_P=
  if ! reset_native_verify; then
    GATE_HARDFAILS=$(( ${GATE_HARDFAILS:-0} + 1 ))
    log "  [gate] native charging did not return after a full reset (a prior switch hard-latched, #$GATE_HARDFAILS)"
    [ "${GATE_HARDFAILS:-0}" -ge 2 ] && { warn "charging could not be restored after repeated resets -- a tested switch latches and needs a physical replug/reboot. Stopping live tests; the verdict uses the switches already verified plus ACC history. Unplug+replug once (or reboot), then re-run to test the rest."; SKIPALL=1; }
    return 1
  fi
  if [ "$BLINDV" = 1 ]; then
    gt=0
    while [ "$gt" -lt 4 ]; do
      [ "$(bcharge)" = 1 ] && { _gv="$(vmv)"; [ "${_gv:-0}" -gt "${V0:-0}" ] 2>/dev/null && V0="$_gv"; [ "${V0:-0}" -gt 0 ] 2>/dev/null || V0=1; return 0; }
      [ "$gt" = 2 ] && defaults_native
      sleep 2; gt=$((gt+1))
    done
    log "  [skip: charging-state did not return between tests]"
    return 1
  fi
  gt=0
  while [ "$gt" -lt 4 ]; do
    gc="$(med_cur)"; gm="$(abs "$gc")"
    if [ "$(sgn "$gc")" = "$CHGDIR" ] && [ "$gm" -gt "$THR" ] 2>/dev/null; then
      ABSB="$gm"
      HALF=$(( ABSB/2 )); [ "$HALF" -gt 0 ] || HALF=1
      NEAR=$(( ABSB - ABSB/8 )); [ "$NEAR" -gt 0 ] || NEAR=1
      return 0
    fi
    [ "$gt" = 2 ] && defaults_native
    sleep 2; gt=$((gt+1))
  done
  GATE_FAILS=$((GATE_FAILS+1))
  if [ "$CUR_USABLE" = 1 ] && [ "$GATE_FAILS" -ge 2 ] && [ "$(read_st)" = Charging ]; then
    BLINDV=1; CUR_USABLE=0; PROOF="status+charge_type+voltage"
    [ "$V0" -gt 0 ] 2>/dev/null || V0="$(vmv)"; [ "$V0" -gt 0 ] 2>/dev/null || V0=1
    warn "current-sign readings unstable (the |current| sign keeps flipping -- common on MediaTek) -> switching to BLIND verification (status/charge_type/voltage) for the rest of the run instead of skipping."
    return 0
  fi
  log "  [skip: charging did not resume between tests]"
  return 1
}

SAMP_N=0; SAMP_LAST=1; SAMP_FIRST=1; C1=0; CL=0; ST3=Charging; ST4=Charging
_obsrow(){ log "$(printf '      %-9s|  %-16s|  %s' "$1" "$2" "$3")"; }
_obs_legend(){
  [ "${OBS_LEG:-0}" = 1 ] && return; OBS_LEG=1
  case "$CHGDIR" in n) _ocd="NEGATIVE (positive = discharging)";; *) _ocd="POSITIVE (negative = discharging)";; esac
  log "      how to read: on this phone charging current is $_ocd. A switch HELD if 'engaged'"
  log "                   current goes to ~0 (or reverses) and STAYS; it did NOT hold if it stays"
  log "                   at the native charging value. Voltage sags a little once charging stops."
}
_mA(){ local c; case "$1" in unknown|'') echo n/a; return;; esac; c="$(san "$1")"; echo $((c / 1000)); }
hold_probe(){
  stop_check
  SAMP_N=0; SAMP_FIRST=1; SAMP_LAST=1; C1=0; CL=0; ST3=Charging; ST4=Charging
  if [ "$BLINDV" = 1 ]; then
    sleep "$POLL"; bg1="$(bcharge)"; SAMP_FIRST="$bg1"; C1="$bg1"
    sleep "$POLL"; bg2="$(bcharge)"
    sleep "$POLL"; bg3="$(bcharge)"
    SAMP_N=$(( bg1 + bg2 + bg3 )); SAMP_LAST="$bg3"; CL="$bg3"; ST3="$(read_st)"; ST4="$ST3"
    if [ "$SAMP_LAST" = 0 ]; then
      sleep 4; bg4="$(bcharge)"; CL="$bg4"; SAMP_LAST="$bg4"; [ "$bg4" = 1 ] && SAMP_N=3; ST4="$(read_st)"
    fi
    BL_ONLINE="$(inp_online)"; BL_CT="$(chg_type)"; BL_VLAST="$(vmv)"; BL_WHY="status=$ST4 ct=$BL_CT v=${BL_VLAST}mV online=$BL_ONLINE"
    return
  fi
  _xs=0; { [ "${WEAK_CHARGER:-0}" = 1 ] || [ "${WANT_UNPLUG:-0}" = 1 ]; } && _xs=1
  sleep "$POLL"; C1="$(med_cur)"; SAMP_FIRST="$(is_charging "$C1")"; g1="$SAMP_FIRST"
  if [ "$_xs" = 0 ] && [ "$g1" = 1 ] && [ "$(abs "$C1")" -ge "$NEAR" ] 2>/dev/null; then
    sleep "$POLL"; _hb="$(med_cur)"
    if [ "$(is_charging "$_hb")" = 1 ] && [ "$(abs "$_hb")" -ge "$NEAR" ] 2>/dev/null; then
      SAMP_N=3; SAMP_LAST=1; CL="$_hb"; return
    fi
    g1="$(is_charging "$_hb")"; C1="$_hb"; SAMP_FIRST="$g1"
  fi
  sleep "$POLL"; c2="$(med_cur)"; g2="$(is_charging "$c2")"
  if [ "$_xs" = 0 ] && [ "$g1" = 0 ] && [ "$g2" = 0 ]; then _hs="$(read_st)"; st_notchg "$_hs" && { SAMP_N=0; SAMP_LAST=0; CL="$c2"; ST3="$_hs"; ST4="$_hs"; return; }; fi
  sleep "$POLL"; c3="$(med_cur)"; g3="$(is_charging "$c3")"
  CL="$c3"; SAMP_LAST="$g3"; SAMP_N=$(( g1 + g2 + g3 ))
  ST3="$(read_st)"; ST4="$ST3"
  if { [ "$SAMP_LAST" = 0 ] && [ "$SAMP_N" -lt 3 ]; } || { st_notchg "$ST3" && [ "$SAMP_LAST" = 1 ]; }; then
    sleep 6; c4="$(med_cur)"; g4="$(is_charging "$c4")"
    if [ "$SAMP_LAST" = 0 ]; then
      CL="$c4"; SAMP_LAST="$g4"
      [ "$g4" = 1 ] && SAMP_N=3
    fi
    ST4="$(read_st)"
  fi
  if [ "$_xs" = 1 ]; then
    sleep 1; _e1="$(med_cur)"; sleep 1; _e2="$(med_cur)"; sleep 1; _e3="$(med_cur)"
    CL="$(med3 "$_e1" "$_e2" "$_e3")"; SAMP_LAST="$(is_charging "$CL")"
    _em=$(( $(is_charging "$_e1") + $(is_charging "$_e2") + $(is_charging "$_e3") ))
    [ "$_em" -ge 2 ] && { SAMP_LAST=1; [ "$SAMP_N" -lt 2 ] && SAMP_N=3; }
    [ "$_em" -le 1 ] && { SAMP_LAST=0; SAMP_N="$_em"; }
  fi; }
st_notchg(){ local v; case "$1" in Discharging|discharging|"Not charging"|"not charging"|NotCharging|notcharging) return 0;; *) return 1;; esac; }
chgin_low(){ [ "$(input_sample)" = low ]; }

reg_add(){ _rga="$(printf '%s' "$1" | tr 'A-Z' 'a-z')"; case "$_rga" in cut-*) _rga=cut;; esac
  printf '%s\t%s\t%s\t%s\n' "$_rga" "${2:--}" "${3:--}" "${4:--}" >> "$REG" 2>/dev/null; }

route_stab(){
  _rc="$1"; _rl="$2"; _rp="$3"; _ron="$4"; _roff="$5"; _rs="$6"
  printf '%s\t%s\n' "$_rl" "$_rs" >> "$BK/stab" 2>/dev/null
  case "$_rc" in
    NOT-HELD)
      NOTHELD="$NOTHELD|$_rl"; reg_add not-held "" no-effect "$_rl"
      log "  [not a switch] $_rl -- the pack went on taking charge; not offered"
      return 1;;
    THROTTLE)
      THROTTLE="$THROTTLE|$_rl"; reg_add throttle "$_rp $_ron $_roff" throttle "$_rl"
      log "  [throttle] $_rl -- reduced, not stopped; recorded as THROTTLE, not a cut"
      return 1;;
  esac
  if [ "$_rs" = leaky ]; then
    LEAKY="$LEAKY|$_rl"; reg_add "$_rc" "$_rp $_ron $_roff" leaky "$_rl"
    ADDLINES="$ADDLINES
    $_rp $_ron $_roff ($_rc, LEAKY: re-arms even when re-applied -- overcharge risk, not recommended)"
    return
  fi
  if [ "$_rs" = inconclusive ]; then
    INCONC="$INCONC|$_rl"; reg_add "$_rc" "$_rp $_ron $_roff" inconclusive "$_rl"
    ADDLINES="$ADDLINES
    $_rp $_ron $_roff ($_rc, INCONCLUSIVE: grade cut short by the run deadline -- re-run Deep to confirm before pinning)"
    return
  fi
  _sn=; [ "$_rs" = daemon-held ] && _sn=", daemon-held (re-arms alone but the daemon holds it flat)"
  if ! on_sane "$_rp $_ron $_roff" "$_rl"; then
    case "$_rc" in
      BYPASS) BYPASS="$BYPASS|$_rl";;
      DRAIN)  DRAIN="$DRAIN|$_rl";;
      *)      CUT="$CUT|$_rl";;
    esac
    reg_add "$_rc" "" "$_rs" "$_rl"
    return
  fi
  case "$_rc" in
    BYPASS) BYPASS="$BYPASS|$_rl"; { [ "$_rs" = holds-alone ] && [ "$BLINDV" = 0 ]; } && BYPASS_HELD="$BYPASS_HELD|$_rl"; [ -n "$CFG_BYPASS" ] || CFG_BYPASS="$_rp $_ron $_roff";;
    DRAIN) DRAIN="$DRAIN|$_rl"; [ -n "$CFG_DRAIN" ] || CFG_DRAIN="$_rp $_ron $_roff";;
    *) CUT="$CUT|$_rl"; [ -n "$CFG_CUT" ] || CFG_CUT="$_rp $_ron $_roff";;
  esac
  reg_add "$_rc" "$_rp $_ron $_roff" "$_rs" "$_rl"
  WORKING="${WORKING:-$_rl ($_rc)}"
  ADDLINES="$ADDLINES
    $_rp $_ron $_roff ($_rc$_sn)"; }

resume_check(){
  local rbrk rc ri rok rw
  ri=0; rok=0; rc=
  while [ "$ri" -lt 3 ]; do
    stop_check
    sleep 3
    if [ "$(chg_now)" = 1 ]; then rok=1; break; fi
    ri=$((ri+1))
  done
  rc="$(resume_desc)"
  if [ "$rok" = 1 ]; then
    RESUMES="$RESUMES|$1=OK"
    log "    resume: OK (charging back, $rc after ~$(( ri*3 + 3 ))s)"
  else
    defaults_native; sleep 3
    if [ "$(chg_now)" = 1 ]; then
      RESUMES="$RESUMES|$1=after-reset"
      log "    resume: only after a full native reset (ACC should rewrite defaults on resume for this switch)"
    elif recover_online 30 && { sleep 2; [ "$(chg_now)" = 1 ]; }; then
      RESUMES="$RESUMES|$1=after-rekick"
      log "    resume: OK after an APSD/AICL re-kick (~the firmware had dropped to online=0; no replug needed)"
    else
      rw=12; rok=0; rbrk=0
      while [ "$rw" -lt 90 ]; do
        over && { rbrk=1; break; }
        stop_check
        sleep 6; rw=$((rw+6))
        if [ "$(chg_now)" = 1 ]; then rok=1; break; fi
      done
      if [ "$rok" = 1 ]; then
        RESUMES="$RESUMES|$1=SLOW(${rw}s)"
        log "    resume: SLOW -- charging returned after ~${rw}s (latch clears via state machine; ACC must re-arm on plug and tolerate the delay)"
        warn "switch $1 re-arms SLOWLY (~${rw}s) after pause -- not instant, but no replug needed"
      elif [ "$rbrk" = 1 ]; then
        RESUMES="$RESUMES|$1=UNKNOWN(deadline-at-${rw}s)"
        log "    resume: UNKNOWN -- run deadline hit after ${rw}s of waiting; re-run to classify (not marked latching)"
      else
        STUCKS="$STUCKS|$1"; RESUMES="$RESUMES|$1=STUCK"
        log "    resume: STUCK -- no re-arm within ~${rw}s (latching switch: needs replug/reboot)"
        warn "switch $1 LATCHES after pause (did not resume in ${rw}s) -- ACC needs a re-arm strategy for it"
      fi
    fi
  fi; }

test_switch(){
  lbl="$1"; p="$2"; onv="$3"; offv="$4"
  [ "$ACTIVE" = 1 ] || return
  # A single-node probe needs two distinct states; no-op writes prove nothing.
  if [ -z "$onv" ] || [ -z "$offv" ] || [ "$onv" = "$offv" ]; then
    log "  [no-transition] $lbl (empty or equal ON/OFF values; not probed)"
    return
  fi
  over && { log "  [deadline] $lbl"; return; }
  ex "$p" || return
  kernel_owned_probe "$p" && { log "  [kernel-owned] $lbl (firmware control; not probed or replayed)"; return; }
  printf '%s' "$p" | grep -Eiq "$DANGER_RE" && { log "  [danger-skip] $lbl (never written: matches safety deny-list)"; return; }
  printf '%s' "$p" | grep -Eiq "$SUPERDENY_RE" && { log "  [danger-skip] $lbl (never written: protected node family -- fuel-gauge/bms/PD/regulator/thermal)"; return; }
  grep -qxF "$p" "$BK/dead" 2>/dev/null && { log "  [skip dead] $lbl (a prior write to this node was rejected)"; return; }
  cur="$(rd "$p" | sed -n '1p')"
  _cvg="$(printf '%s' "$cur" | tr 'A-Z' 'a-z')"
  case "$_cvg" in ''|0|1|"0 0"|"0 1"|enabled|disabled|on|off|true|false|[0-9]|[0-9][0-9]|[0-9][0-9][0-9]|[0-9][0-9][0-9][0-9]|[0-9][0-9][0-9][0-9][0-9]|[0-9][0-9][0-9][0-9][0-9][0-9]|[0-9][0-9][0-9][0-9][0-9][0-9][0-9]|[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]) :;; *) return;; esac
  [ -w "$p" ] || { log "  [read-only] $lbl"; return; }
  gate || return
  bwi=0
  while [ "$(chg_now)" != 1 ] && [ "$bwi" -lt 12 ]; do over && break; stop_check; sleep 3; bwi=$((bwi+3)); [ "$bwi" = 6 ] && recover_online 12 >/dev/null 2>&1; done
  [ "$bwi" -gt 0 ] && log "  [baseline] $lbl: waited ${bwi}s for clean charging before test"
  snap_add "$p"
  printf '%s|%s\n' "$p" "$offv" >> "$BK/tested"
  _obs_bc="$(med_cur)"; _obs_bv="$(vmv)"
  LASTW_P="$p"; LASTW_L="$lbl"; LIVE_N=$(( ${LIVE_N:-0} + 1 ))
  wr "$p" "$offv" || { bl_has "$p" || { log "  [write-fail] $lbl"; printf '%s\n' "$p" >> "$BK/dead" 2>/dev/null; }; return; }
  case "$offv" in
    ''|*[!0-9]*) :;;
    *) _rbv="$(rd "$p" | sed -n '1p')"
       [ "$_rbv" = "$offv" ] || mtk_current_flag "$p" || { log "  $lbl -> off=$offv reads-back $_rbv [no-stick: driver clamped/rejected -- not a real switch]"; printf '%s\n' "$p" >> "$BK/dead" 2>/dev/null; wr "$p" "${cur:-$onv}" 2>/dev/null; sleep 1; return; }
       ;;
  esac
  hold_probe
  if [ "$BLINDV" = 0 ]; then
    _obs_legend
    log "    -- $lbl"
    _obsrow state current voltage
    _obsrow native "$(_mA "${_obs_bc:-0}") mA" "${_obs_bv:-?} mV  (charging)"
    _obsrow engaged "$(_mA "$C1") -> $(_mA "$CL") mA" "$(vmv) mV"
  fi
  held=0; [ "$SAMP_LAST" = 0 ] && [ "$SAMP_N" -lt 3 ] && held=1
  if [ "$held" = 1 ]; then
    k0="$(classify_held)"
    if [ "$k0" = NOT-HELD ]; then
      log "  $lbl -> off=$offv [no effect: charge_counter kept RISING through the hold window -- the pack went on taking charge]"
      wr "$p" "${cur:-$onv}"; sleep 1
      return
    fi
    if [ "$BLINDV" = 1 ]; then det="blind[$BL_WHY]"; else det="first=$C1 last=$CL"; fi
    if [ "${MODE:-quick}" != complete ] && [ -n "${BYPASS_HELD:-}${CFG_LEVEL:-}" ] && [ "$k0" != BYPASS ]; then
      STAB=daemon-held
      log "  $lbl -> off=$offv $det [$k0] (quick: a perfect switch already won -- alternative kept, not deep-graded)"
    else
    _pg="$(awk -F'\t' -v n="$p" '$1==n{v=$2} END{print v}' "$BK/graded" 2>/dev/null)"
    if [ -n "$_pg" ]; then
      _gc0="$(counter_value "$BATT/charge_counter")"; _gci=0; _gleak=0
      while [ "$_gci" -lt 2 ]; do over && break; stop_check; wr "$p" "$offv" 2>/dev/null; sleep 5; _gci=$((_gci+1))
        _gcn="$(counter_value "$BATT/charge_counter")"; [ -n "$_gc0" ] && [ "${_gcn:-0}" -gt "$(( ${_gc0:-0} + 4000 ))" ] 2>/dev/null && { _gleak=1; break; }
      done
      if [ "$_gleak" = 1 ]; then STAB=leaky; else STAB="$_pg"; fi
      log "  $lbl -> off=$offv $det [$k0] [$STAB -- same node already graded; short $(( _gci*5 ))s re-confirm]"
    else
    lcap0="$(san "$(read1 "$BATT/capacity")")"; lcc0="$(counter_value "$BATT/charge_counter")"; rwi=0; rcons=0; rearmed=0; _rdl=0
    _rwmax=4; { [ "${MODE:-quick}" = complete ] || [ "${CHG_FAMILY:-}" = oplus ]; } && _rwmax=8
    while [ "$rwi" -lt "$_rwmax" ]; do
      over && { _rdl=1; break; }; stop_check; sleep 6; rwi=$((rwi+1))
      if [ "$(chg_now)" = 1 ]; then rcons=$((rcons+1)); [ "$rcons" -ge 2 ] && { rearmed=1; break; }; else rcons=0; fi
      lcapn="$(san "$(read1 "$BATT/capacity")")"; [ "${lcapn:-0}" -gt "${lcap0:-0}" ] 2>/dev/null && { rearmed=1; break; }
      lccn="$(counter_value "$BATT/charge_counter")"; [ -n "$lcc0" ] && [ "${lccn:-0}" -gt "$(( ${lcc0:-0} + 1500 ))" ] 2>/dev/null && { rearmed=1; break; }
    done
    if [ "$rearmed" = 0 ] && [ "$_rdl" = 1 ]; then
      STAB=inconclusive
      log "  $lbl -> off=$offv $det [$k0] INCONCLUSIVE -- held so far but the run deadline cut the re-arm grade; re-run to confirm (not pinned)"
    elif [ "$rearmed" = 0 ]; then
      STAB=holds-alone; [ "$rwi" -ge "$_rwmax" ] && LONGOK="$LONGOK|$lbl"
      log "  $lbl -> off=$offv $det [$k0] HELD-ALONE (+$(( rwi*6 ))s passive, no re-arm)"
    else
      dcap0="$(san "$(read1 "$BATT/capacity")")"; dcc0="$(counter_value "$BATT/charge_counter")"; di=0; leak=0; _flat=0; _ldl=0
      while [ "$di" -lt 8 ]; do
        over && { _ldl=1; break; }; stop_check
        wr "$p" "$offv" 2>/dev/null
        sleep 5; di=$((di+1))
        dcapn="$(san "$(read1 "$BATT/capacity")")"; [ "${dcapn:-0}" -gt "${dcap0:-0}" ] 2>/dev/null && { leak=1; break; }
        dccn="$(counter_value "$BATT/charge_counter")"
        if [ -n "$dcc0" ] && [ "${dccn:-0}" -gt "$(( ${dcc0:-0} + 4000 ))" ] 2>/dev/null; then leak=1; break; fi
        if [ -n "$dcc0" ] && [ "${dccn:-0}" -le "${dcc0:-0}" ] 2>/dev/null; then _flat=$((_flat+1)); [ "$_flat" -ge 3 ] && break; else _flat=0; fi
      done
      if [ "$leak" = 1 ]; then
        STAB=leaky
        log "  $lbl -> off=$offv $det [$k0] LEAKY (re-arms AND still creeps when re-applied every 5s -- daemon cannot hold it, overcharge risk)"
      elif [ "$leak" = 0 ] && [ "$_ldl" = 1 ] && [ "$_flat" -lt 3 ]; then
        STAB=inconclusive
        log "  $lbl -> off=$offv $det [$k0] INCONCLUSIVE -- re-arms; leak-test hit the run deadline before a verdict; re-run to confirm (not pinned)"
      else
        STAB=daemon-held
        log "  $lbl -> off=$offv $det [$k0] DAEMON-HELD (re-arms alone but held FLAT when re-applied each poll -- usable, the daemon holds it)"
      fi
    fi
    printf '%s\t%s\n' "$p" "$STAB" >> "$BK/graded" 2>/dev/null
    fi
    fi
    route_stab "$k0" "$lbl" "$p" "$onv" "$offv" "$STAB"
    { [ "$STAB" != leaky ] && [ -z "$TEACH_P" ]; } && case "$k0" in CUT*|BYPASS) TEACH_P="$p"; TEACH_ON="${cur:-$onv}"; TEACH_OFF="$offv";; esac
  else
    if [ "$SAMP_FIRST" = 0 ] && [ "$SAMP_LAST" = 1 ]; then
      dcap0="$(san "$(read1 "$BATT/capacity")")"; dcc0="$(counter_value "$BATT/charge_counter")"; di=0; leak=0; _flat=0
      while [ "$di" -lt 8 ]; do
        over && break; stop_check; wr "$p" "$offv" 2>/dev/null; sleep 5; di=$((di+1))
        dcapn="$(san "$(read1 "$BATT/capacity")")"; [ "${dcapn:-0}" -gt "${dcap0:-0}" ] 2>/dev/null && { leak=1; break; }
        dccn="$(counter_value "$BATT/charge_counter")"
        if [ -n "$dcc0" ] && [ "${dccn:-0}" -gt "$(( ${dcc0:-0} + 4000 ))" ] 2>/dev/null; then leak=1; break; fi
        if [ -n "$dcc0" ] && [ "${dccn:-0}" -le "${dcc0:-0}" ] 2>/dev/null; then _flat=$((_flat+1)); [ "$_flat" -ge 3 ] && break; else _flat=0; fi
      done
      if [ "$leak" = 0 ]; then
        wr "$p" "$offv"; sleep "$POLL"
        if [ "$BLINDV" = 1 ]; then hold_probe; k0="$(classify_held)"
        else _kon=0; _kdr=0; for _ki in 1 2 3; do online_now && _kon=$((_kon+1)); _kc="$(med_cur)"; { [ "$(sgn "$_kc")" != "$CHGDIR" ] && [ "$(abs "$_kc")" -gt "$IDLE" ] 2>/dev/null; } && _kdr=$((_kdr+1)); sleep 1; done
          if [ "$_kon" -lt 2 ]; then k0=CUT-input; elif [ "$_kdr" -ge 2 ]; then k0=DRAIN
          elif [ "$(is_idle "$_kc")" = 1 ] && input_flowing; then k0=BYPASS; else k0=CUT; fi; fi
        STAB=daemon-held
        log "  $lbl -> off=$offv first=$C1 re-arms fast but DAEMON-HELD [$k0]: held FLAT (no net charge +$(( di*5 ))s) when re-applied each poll -- usable, the daemon holds it"
        route_stab "$k0" "$lbl" "$p" "$onv" "$offv" "$STAB"
        { [ -z "$TEACH_P" ]; } && case "$k0" in CUT*|BYPASS) TEACH_P="$p"; TEACH_ON="${cur:-$onv}"; TEACH_OFF="$offv";; esac
      else
        REASSERT="$REASSERT|$lbl"; log "  $lbl -> off=$offv first=$C1 last=$CL DROPPED-THEN-RESUMED + still creeps when re-applied [LEAKY: WOULD OVERCHARGE - do NOT use]"
      fi
    else
      _uv="$(classify_unheld "$C1" "$CL" "$ST3" "$ST4" "$(chgin_low && echo 1 || echo 0)" "$HALF" "$IDLE" "$BLINDV")"
      case "$_uv" in
        CUT)
          log "  $lbl -> off=$offv first=$C1 last=$CL status=$ST3/$ST4 input~0 HELD-status [CUT]"
          route_hit CUT "$lbl" "$p $onv $offv (CUT, status-verified: current sensor is unsigned on this kernel)"
          [ -z "$TEACH_P" ] && { TEACH_P="$p"; TEACH_ON="${cur:-$onv}"; TEACH_OFF="$offv"; } ;;
        THROTTLE)
          THROTTLE="$THROTTLE|$lbl"; reg_add throttle "$p $onv $offv" throttle "$lbl"; log "  $lbl -> off=$offv first=$C1 last=$CL [THROTTLE: reduced not stopped -- sustained across both samples]" ;;
        *)
          log "  $lbl -> off=$offv first=$C1 last=$CL [no effect]" ;;
      esac
    fi
  fi
  wr "$p" "${cur:-$onv}"; rbk="$(rd "$p" | sed -n '1p')"; [ "$rbk" = "${cur:-$onv}" ] || { wr "$p" "${cur:-$onv}"; log "  [restore-retry] $lbl"; }
  if [ "$held" = 1 ] && [ "${k0:-}" != THROTTLE ]; then resume_check "$lbl"; else sleep 1; fi; }

test_level(){
  [ "${UNKNOWN:-0}" = 1 ] && return
  lbl="$1"; stop="$2"; start="$3"; resume="${4:-100}"; lvl_enf=0
  ex "$stop" || return
  o="$(rd "$stop" | sed -n '1p')"
  case "$o" in ''|*[!0-9-]*) log "  $lbl -> non-numeric ($(printf '%s' "$o" | pclean | cut -c1-40)) [skip]"; return;; esac
  case "$o" in -*) resume="$o";; esac
  [ -w "$stop" ] || { log "  [read-only] $lbl (present, value=$o)"; LEVELOK="$LEVELOK|$lbl(ro)"; return; }
  snap_add "$stop"
  hasstart=0; os=
  [ -n "$start" ] && ex "$start" && { hasstart=1; snap_add "$start"; os="$(rd "$start" | sed -n '1p')"; }
  engage=0; pstop=80
  if [ "$ACTIVE" = 1 ] && [ "$CAP" -ge 12 ] 2>/dev/null && [ "$CAP" -lt 100 ]; then pstop=$(( CAP-5 )); engage=1; fi
  [ "$pstop" -ge 96 ] 2>/dev/null && pstop=95
  [ "$pstop" -le 5 ] 2>/dev/null && { pstop=80; engage=0; }
  [ "$engage" = 1 ] && { gate || engage=0; }
  pstart=$(( pstop-8 )); [ "$pstart" -le 1 ] 2>/dev/null && pstart=1
  [ "$hasstart" = 1 ] && wr "$start" "$pstart"
  wr "$stop" "$pstop"; rb="$(rd "$stop" | sed -n '1p')"
  ok=0
  if [ "$rb" = "$pstop" ]; then ok=1
  else case "$rb" in ''|*[!0-9]*) ok=0;; *) [ "$rb" -gt 0 ] 2>/dev/null && [ "$rb" -lt 100 ] 2>/dev/null && [ "$rb" != "$o" ] && { ok=1; pstop="$rb"; };; esac; fi
  if [ "$ok" = 0 ]; then
    pstop2=$(( pstop-12 )); [ "$pstop2" -le "$pstart" ] 2>/dev/null && pstop2=$(( pstart+2 ))
    if [ "$pstop2" -gt 1 ] 2>/dev/null && [ "$pstop2" -lt 100 ] 2>/dev/null && [ "$pstop2" != "$pstop" ]; then
      wr "$stop" "$pstop2"; rb2="$(rd "$stop" | sed -n '1p')"
      case "$rb2" in ''|*[!0-9]*) :;; *) [ "$rb2" -gt 0 ] 2>/dev/null && [ "$rb2" -lt 100 ] 2>/dev/null && [ "$rb2" != "$o" ] && { ok=1; rb="$rb2"; pstop="$pstop2"; };; esac
    fi
  fi
  if [ "$ok" = 0 ]; then
    log "  $lbl -> wrote $pstop (start->$pstart) read $(printf '%s' "${rb:-?}" | pclean | cut -c1-40) [driver rejected - unsupported]"
    wr "$stop" "$o"; [ "$hasstart" = 1 ] && wr "$start" "$os"; return
  fi
  log "  $lbl -> write/readback OK: limit accepted (wrote $pstop start->$pstart read $rb)"
  if [ "$engage" = 1 ]; then
    sleep "$POLL"
    hold_probe
    [ "$SAMP_LAST" = 1 ] && { sleep "$SETTLE"; hold_probe; }
    _lvl_blind=0; [ "$BLINDV" = 1 ] && _lvl_blind=1
    _lvl_rearm=0; _li=0
    _limax=4; { [ "${MODE:-quick}" = complete ] || [ "${CHG_FAMILY:-}" = oplus ]; } && _limax=8
    if [ "$SAMP_LAST" = 0 ] && [ "$SAMP_N" -lt 3 ] && [ "$_lvl_blind" = 0 ]; then
      while [ "$_li" -lt "$_limax" ]; do over && break; sleep 6; hold_probe; [ "$SAMP_LAST" = 1 ] && { _lvl_rearm=1; break; }; _li=$((_li+1)); done
    fi
    if [ "$(native_verdict "$SAMP_LAST" "$SAMP_N" "$_lvl_blind" "$_lvl_rearm")" = verified ]; then
      log "    engage stop=${pstop}% at SOC ${CAP}% -> last=$CL ENFORCED + held +$(( _li*6 ))s [native limit VERIFIED]"
      LEVELOK="$LEVELOK|$lbl"; WORKING="${WORKING:-$stop (LEVEL)}"; lvl_enf=1
      if [ "$_lvl_blind" = 0 ] && [ "${WEAK_CHARGER:-0}" != 1 ] && ! grep -q '^prioritizeBattIdleMode=no' /data/adb/vr25/acc-data/config.txt 2>/dev/null && [ "$(drain_votes)" -ge 2 ] 2>/dev/null; then
        LVL_DRAIN="$LVL_DRAIN|$lbl"; log "    native limit holds by DRAINING the battery while plugged (last=$CL): a verified cut or bypass is preferred over it"
      fi
      reg_add native-level "$stop $resume pcap" holds-alone "$lbl"
      [ -n "$CFG_LEVEL" ] || CFG_LEVEL="$stop $resume pcap"
      [ -z "$TEACH_P" ] && { TEACH_P="$stop"; TEACH_ON="$resume"; TEACH_OFF="$pstop"; }
      ADDLINES="$ADDLINES
    $stop $resume pcap (native level limit; ON/resume value=$resume to re-arm)"
      if [ "$ENGDUMPED" = 0 ] && [ -s "$SCHG" ]; then
        state_dump "$SHELD" held; ENGDUMPED=1
        OBS_ENGAGE="$(diff_pairs "$SCHG" "$SHELD" | wc -l | tr -d ' ')"
        log "    observe: $OBS_ENGAGE node value(s) changed while firmware held charging off"
        diff_pairs "$SCHG" "$SHELD" | sed -n '1,10p' | pclean2 | while read -r l; do log "      ~ $l"; done
      fi
    else
      _why="value accepted, enforcement not seen in window"
      [ "$_lvl_rearm" = 1 ] && _why="held then RE-ARMED after ~$(( _li*6 ))s -- accepts-but-overshoots, NOT a verified cap"
      [ "$_lvl_blind" = 1 ] && _why="status/voltage moved but the current sensor is BLIND -- cannot prove a level cap holds"
      log "    engage stop=${pstop}% at SOC ${CAP}% -> last=$CL [$_why]"
      LEVELOK="$LEVELOK|$lbl(accepts)"
      [ "$_lvl_rearm" = 1 ] && REASSERT="$REASSERT|$lbl"
    fi
  else
    LEVELOK="$LEVELOK|$lbl(accepts)"
  fi
  wr "$stop" "$o"; [ "$hasstart" = 1 ] && wr "$start" "$os"
  if [ "$lvl_enf" = 1 ]; then resume_check "$lbl"; else sleep 1; fi; }

emit_known(){
[ "${UNKNOWN:-0}" = 1 ] && return
cat <<'EOF'
*/input_suspend|0|1
/sys/class/qcom-battery/input_suspend|0|1
/sys/class/battchg_ext/*input_suspend|0|1
battery/battery_input_suspend|0|1
battery/charging_enabled|1|0
battery/battery_charging_enabled|1|0
/sys/class/qcom-battery/charging_enabled|1|0
*/charging_enabled|1|0
*/charging_enable|1|0
*/charge_enabled|1|0
*/enable_charging|1|0
*/enable_charger|1|0
*/charger_control|1|0
*/charging_state|enabled|disabled
battery/op_disable_charge|0|1
battery/batt_slate_mode|0|1
battery/charge_disable|1|0
*/charge_disable|0|1
*/disable_charging|0|1
/sys/oplus/battery/mmi_charging_enable|1|0
/sys/class/oplus_chg/battery/mmi_charging_enable|1|0
battery/mmi_charging_enable|1|0
/sys/devices/platform/soc/soc:oplus,chg_intf/oplus_chg/battery/chg_enable|1|0
/proc/oplus-votable/CHG_DISABLE/force_active|0|1
battery_ext/smart_charging_interruption|0|1
/sys/class/cms_class/disable_charge|0|1
/sys/class/qcom-battery/batt_protect_en|0|1
/sys/class/qcom-battery/night_charging|0|1
battery/night_charging|0|1
/sys/class/hw_power/charger/charge_data/enable_charger|1|0
/sys/devices/platform/huawei_charger/enable_charger|1|0
/sys/devices/platform/lge-unified-nodes/charging_enable|1|0
/sys/devices/platform/lge-unified-nodes/charging_completed|0|1
/sys/devices/platform/charger/bypass_charger|0|1
/sys/devices/platform/mt-battery/disable_charger|0|1
/proc/*disable_chrg|0|1
/sys/module/pm*_charger/parameters/disabled|0|1
/sys/class/asuslib/charging_suspend_en|0|1
/sys/class/asuslib/charger_limit_en|0|1
/sys/devices/platform/soc/soc:qcom,pmic_glink/soc:qcom,pmic_glink:qcom,battery_charger/force_charger_suspend|0|1
/sys/devices/platform/soc/soc:qcom,pmic_glink/soc:qcom,pmic_glink:mmi,qti-glink-charger/force_usb_suspend|0|1
*/device/force_charger_suspend|0|1
*/force_chg_usb_suspend|0|1
/sys/kernel/debug/google_charger/input_suspend|0|1
/sys/kernel/debug/google_charger/chg_suspend|0|1
/sys/kernel/nubia_charge/charger_bypass|off|on
EOF
for ek_mtk in $(mtk_current_flags "$PSY"); do printf '%s|0|1\n' "$ek_mtk"; done
}

expand_paths(){
  local f pat
  pat="$1"
  case "$pat" in
    /*) for f in $pat; do ex "$f" && printf '%s\n' "$f"; done;;
    *) for f in $PSY/$pat; do ex "$f" && printf '%s\n' "$f"; done;;
  esac; }

log ""
log "==== LAYER S1 - smart-observe: charger drivers, kernel log, votables ===="
DRVS=""
for d in $PSY/*/device/driver; do
  lyr_skip S1 && break
  ex "$d" || continue
  dn="$(basename "$(readlink -f "$d" 2>/dev/null)" 2>/dev/null)"
  [ -n "$dn" ] && case " $DRVS " in *" $dn "*) :;; *) DRVS="$DRVS $dn";; esac
done
[ -n "$DRVS" ] && log "  charger drivers:$DRVS"
MODS="$(ls /sys/module 2>/dev/null | grep -iE 'charg|chg|battery|bq[0-9]|rt[0-9]|sgm[0-9]|smb[0-9]|mp2[0-9]|sc8[0-9]|upm[0-9]|aw3[0-9]|pca9' | sed -n '1,12p')"
nx=0
for m in $MODS $DRVS; do
  [ "$nx" -ge 12 ] && break
  pdir="/sys/module/$m/parameters"
  if [ -d "$pdir" ] && [ -n "$(ls "$pdir" 2>/dev/null)" ]; then
    case " $DDIRS_ALL " in *" $pdir "*) :;; *) DDIRS_ALL="$DDIRS_ALL $pdir"; EXTRA_DIRS="$EXTRA_DIRS $pdir"; nx=$((nx+1));; esac
  fi
  for pd in /sys/devices/platform/*"$m"*; do
    [ -d "$pd" ] || continue
    [ "$nx" -ge 12 ] && break
    case " $DDIRS_ALL " in *" $pd "*) :;; *) DDIRS_ALL="$DDIRS_ALL $pd"; EXTRA_DIRS="$EXTRA_DIRS $pd"; nx=$((nx+1));; esac
  done
done
[ -n "$EXTRA_DIRS" ] && log "  extra vendor dirs from driver map:$EXTRA_DIRS"
log "  dmesg (charge lines, last 24):"
{ if [ "$HAVE_TO" = 1 ]; then timeout "$TO" dmesg 2>/dev/null; else dmesg 2>/dev/null; fi; } | grep -iE 'charg|input_susp|batt.*(en|dis)able|fcc|icl' | tail -24 | cut -c1-160 | pclean2 | while read -r l; do log "    $l"; done
if [ -d /proc/oplus-votable ]; then
  log "  oplus votables: $(ls /proc/oplus-votable 2>/dev/null | tr '\n' ' ')"
fi
for vd in /sys/kernel/debug/*votable* /sys/kernel/debug/pmic-votable; do
  [ -d "$vd" ] || continue
  log "  debugfs votable: $vd: $(ls "$vd" 2>/dev/null | sed -n '1,8p' | tr '\n' ' ')"
done

log ""
log "==== LAYER S2 - smart-observe: what does the FIRMWARE toggle? (unplug diff) ===="
if [ "$ACTIVE" = 1 ] && gate; then
  state_dump "$SCHG"
  log "  charging fingerprint: $(wc -l < "$SCHG" | tr -d ' ') node values captured"
  log ""
  UNP=no; S2_FRAGILE=0
  case "${DRVS:-}" in *qpnp-smb*|*smb138*|*smb139*|*smb1390*|*smb1394*|*pmi632*|*pmi8998*|*pm7250*|*pm8550*|*oplus*|*mtk*|*mt[0-9]*) S2_FRAGILE=1;; esac
  if [ "$WANT_UNPLUG" != 1 ]; then
    log "  (not asking you to unplug in this mode -- some chargers drop their negotiation if unplugged"
    log "   mid-scan. LAYER 5's engage-diff still reads the firmware and the by-name layers find your switch"
    log "   without it. Keep the charger plugged in. For the HIGHEST-accuracy scan, re-run with --unplug"
    log "   (Highest accuracy in AccA) -- you'll be asked to unplug, and may need to replug.)"
  else
    log ""
    log "  ========================================================================"
    log "  >>>  HIGHEST ACCURACY: UNPLUG the charger for ~10s then plug it back in"
    log "  ========================================================================"
    log "  Why: when power leaves, the firmware writes its OWN charge-control nodes to their exact off-values"
    log "       (any shape -- 0/1, a number, even a string/opcode), and gives a ground-truth charge-stop"
    log "       signal even with no current sensor. This is the second, independent way to find + verify"
    log "       switches -- the most reliable on an unknown phone. (We only READ here. No writes.)"
    [ "$S2_FRAGILE" = 1 ] && log "  NOTE: your charger may drop fast-charge after this -- if it stops charging, just unplug + replug once more."
    _s2wait=30
    log "  Waiting up to ${_s2wait} sec for the UNPLUG..."
    ui=0
    while [ "$ui" -lt "$_s2wait" ]; do
      plugged || { UNP=yes; break; }
      sleep 1; ui=$((ui+1))
    done
  fi
  if [ "$UNP" = yes ]; then
    log "  charger removed -- reading the firmware's own switch writes..."
    et=0
    while [ "$et" -lt 4 ]; do
      log "    event t=${et}s status=$(read_st) current=$(rd_current "$CURF") online=$(online_now && echo 1 || echo 0)"
      sleep 1; et=$((et+1))
    done
    state_dump "$SUNP"
    OBS_UNPLUG="$(diff_pairs "$SCHG" "$SUNP" | wc -l | tr -d ' ')"
    log "  observe: $OBS_UNPLUG node value(s) changed when the firmware stopped charging"
    diff_pairs "$SCHG" "$SUNP" | sed -n '1,15p' | pclean2 | while read -r l; do log "    ~ $l"; done
    log ""
    log "  ========================================================================"
    log "  >>>  THANK YOU! NOW PLUG THE CHARGER BACK IN (waiting up to 60s)"
    log "  ========================================================================"
    ri=0
    while [ "$ri" -lt 60 ]; do
      plugged && break
      sleep 2; ri=$((ri+2))
      [ "$(( ri % 10 ))" = 0 ] && log "    ...waiting for charger ($(( 60 - ri ))s left)..."
    done
    if plugged; then
      if online_now; then
        log "  re-plugged -- thank you! Resuming Deep scan..."
      elif recover_online 45; then
        log "  re-negotiated OK (APSD/AICL re-kicked) -- charging is back; resuming Deep scan..."
      else
        warn "charger present but the firmware did NOT re-negotiate (online=0) even after an APSD/AICL re-kick. Use a SLOW/standard USB charger, or physically unplug + re-plug once more; later live tests auto-skip until charging resumes."
      fi
      sleep "$SETTLE"
      if [ "${CUR_USABLE:-1}" = 1 ] && [ -n "${CHGDIR:-}" ]; then
        _stz=0; _stok=0
        while [ "$_stz" -lt 24 ]; do
          over && break
          _stc="$(med_cur)"
          if [ "$(sgn "$_stc")" = "$CHGDIR" ] && [ "$(abs "$_stc")" -gt "$THR" ] 2>/dev/null; then _stok=$((_stok+1)); [ "$_stok" -ge 3 ] && break; else _stok=0; fi
          sleep 2; _stz=$((_stz+2))
        done
        [ "$_stok" -ge 3 ] && log "  charger re-stabilized after replug (~${_stz}s, current steady) -- staying in PRECISE current mode" || log "  charger still ramping after replug (~${_stz}s) -- proceeding"
      fi
    else
      warn "charger not re-plugged after 60s; later live tests may be skipped (charging restored)"
    fi
  else
    log "  (no unplug detected -- skipped. The engage-diff in LAYER 5 still observes the firmware.)"
  fi
else
  log "  (skipped -- no active charging to fingerprint)"
fi

log ""
stop_check; acc_hold_off
log "==== LAYER 4 - known charge switches (adaptive HOLD verify) ===="
[ "$ACTIVE" = 1 ] || log "  (active hold-tests skipped -- see warnings)"
CAND="$BK/cand.tsv"; true > "$CAND"
emit_known | while IFS='|' read -r pat onv offv; do
  [ -n "$pat" ] || continue
  for f in $(expand_paths "$pat"); do
    case "$f" in *current_now*|*voltage*|*temp*|*capacity*|*present*|*status*) continue;; esac
    if mtk_current_flag "$f"; then printf '%s\t0\t1\n' "$f"
    else printf '%s\t%s\t%s\n' "$f" "$onv" "$offv"; fi
  done
done | sort -u > "$CAND"
_paths_on=""
for _s in usb main pc_port dc wireless wls ac; do
  [ -e "$PSY/$_s/online" ] && [ "$(read1 "$PSY/$_s/online" 2>/dev/null)" = 1 ] && _paths_on="$_paths_on $_s"
done
[ -n "$_paths_on" ] && log "  active charger path(s):$_paths_on"
FAST_CHG=0; _utype=
for _s in usb $_paths_on; do
  [ "$_s" = usb ] && [ "$(read1 $PSY/usb/online 2>/dev/null)" != 1 ] && [ "$(read1 $PSY/usb/present 2>/dev/null)" != 1 ] && continue
  _utype="$_utype $(read1 $PSY/$_s/type 2>/dev/null) $(read1 $PSY/$_s/real_type 2>/dev/null)"
  _uv=$(voltage_mv "$PSY/$_s/voltage_now" 2>/dev/null)
  [ "${_uv:-0}" -ge 7000 ] 2>/dev/null && { FAST_CHG=1; _utype="$_utype ${_uv}mV"; }
done
case "$_utype" in *HVDCP*|*PD*|*PPS*|*DASH*|*WARP*|*SCP*|*VOOC*) FAST_CHG=1;; esac
DEFER_INPUT=0; [ "$FAST_CHG" = 1 ] && [ "${MODE:-quick}" != complete ] && DEFER_INPUT=1
true > "$BK/deferred"
[ "$DEFER_INPUT" = 1 ] && log "  fast charger ($_utype), quick mode -- input-cut switches deferred to last-resort (avoids de-negotiation; Deep maps them all)"
while IFS="	" read -r f onv offv; do
  stop_check
  [ -n "$f" ] || continue
  case "$f" in *input_suspend*|*force*suspend*|*usb_suspend*|*chg_suspend*|*charging_suspend*)
    if [ "$DEFER_INPUT" = 1 ]; then printf '%s\t%s\t%s\n' "$f" "$onv" "$offv" >> "$BK/deferred"; log "  [defer] $f (input-cut on a fast charger -- only tested last, if nothing safer holds)"; continue; fi;; esac
  _ps=""; case "$f" in
    "$PSY"/*) _ps="${f#$PSY/}"; _ps="${_ps%%/*}";;
  esac
  if [ -n "$_ps" ] && [ -n "$_paths_on" ]; then
    case " $_paths_on " in *" $_ps "*) :;;
      *) case "$_ps" in
           wireless|wls|dc) log "  [path-skip] $f (path '$_ps' offline; only:$_paths_on)"; continue;;
         esac;;
    esac
  fi
  test_switch "$f" "$f" "$onv" "$offv"
done < "$CAND"

if [ "$ACTIVE" = 1 ] && [ "${UNKNOWN:-0}" != 1 ]; then
  log ""
  stop_check; acc_hold_off
  log "==== LAYER 4b - ordered groups + current-zero family ===="
  if ex "$PSY/battery/op_disable_charge" && ex "$PSY/battery/charging_enabled"; then
    over || if gate; then snap_add "$PSY/battery/charging_enabled"; snap_add "$PSY/battery/op_disable_charge"
      cce="$(rd $PSY/battery/charging_enabled | sed -n '1p')"; cop="$(rd $PSY/battery/op_disable_charge | sed -n '1p')"
      wr "$PSY/battery/charging_enabled" 0; wr "$PSY/battery/op_disable_charge" 1
      hold_probe; ghit=0
      if [ "$SAMP_LAST" = 0 ] && [ "$SAMP_N" -lt 3 ]; then
        k="$(classify_held)"; log "  oneplus[charging_enabled=0 + op_disable_charge=1] -> last=$CL HELD-15s [$k]"
        route_hit "$k" "oneplus-seq" "battery/charging_enabled 0 0 battery/op_disable_charge 0 1 battery/charging_enabled 1 1 ($k, ordered)" && ghit=1
      elif [ "$SAMP_FIRST" = 0 ] && [ "$SAMP_LAST" = 1 ]; then
        REASSERT="$REASSERT|oneplus-seq"; log "  oneplus[seq] -> DROPPED-THEN-RESUMED [no-hold]"
      else
        log "  oneplus[charging_enabled=0 + op_disable_charge=1] -> last=$CL [no effect]"
      fi
      wr "$PSY/battery/op_disable_charge" "${cop:-0}"; wr "$PSY/battery/charging_enabled" "${cce:-1}"
      [ "$ghit" = 1 ] && resume_check "oneplus-seq" || sleep 1; fi
  fi
  if ex /proc/mtk_battery_cmd/current_cmd; then
    over || if gate; then snap_add /proc/mtk_battery_cmd/current_cmd; ex /proc/mtk_battery_cmd/en_power_path && snap_add /proc/mtk_battery_cmd/en_power_path
      ep=; ex /proc/mtk_battery_cmd/en_power_path && ep="$(rd /proc/mtk_battery_cmd/en_power_path | sed -n '1p')"
      ex /proc/mtk_battery_cmd/en_power_path && wr /proc/mtk_battery_cmd/en_power_path 1
      wr /proc/mtk_battery_cmd/current_cmd "0 1"
      hold_probe; ghit=0
      if [ "$SAMP_LAST" = 0 ] && [ "$SAMP_N" -lt 3 ]; then
        k="$(classify_held)"; log "  mtk[current_cmd '0 1' + en_power_path] -> last=$CL HELD-15s [$k]"
        if [ "$BLINDV" = 1 ]; then log "  mtk[current_cmd] not offered: no current reading to prove it holds"
        else route_hit "$k" "mtk-current_cmd" "/proc/mtk_battery_cmd/current_cmd 0::0 0::1 ($k; verify long-term, current_cmd often re-asserts)" && ghit=1; fi
      elif [ "$SAMP_FIRST" = 0 ] && [ "$SAMP_LAST" = 1 ]; then
        REASSERT="$REASSERT|mtk-current_cmd"; log "  mtk[current_cmd '0 1'] -> DROPPED-THEN-RESUMED [no-hold: WOULD OVERCHARGE - do NOT use; prefer input_suspend]"
      else
        log "  mtk[current_cmd '0 1'] -> last=$CL [no effect]"
      fi
      wr /proc/mtk_battery_cmd/current_cmd "0 0"; [ -n "$ep" ] && wr /proc/mtk_battery_cmd/en_power_path "$ep"
      [ "$ghit" = 1 ] && resume_check "mtk-current_cmd" || sleep 1; fi
  fi
  GP=""; gn=0
  for f in "$PSY/battery/constant_charge_current" "$PSY/main-charger/current_max" "$PSY/usb/current_max" "$PSY/gccd/current_max" "$PSY/dc/current_max"; do
    ex "$f" && { GP="$GP $f"; gn=$((gn+1)); }
  done
  if [ "$gn" -ge 2 ] && ! over; then
    if gate; then
      true > "$BK/grp.tsv"
      # A GROUP RESTORE MUST NOT REPLAY A COLLAPSED READING EITHER.
      # snap_add already refuses to record 0 for a */current_max node, but grp.tsv is a SECOND,
      # independent snapshot written right here -- and this group is probed after the input_suspend
      # tests, so `rd` can legitimately return 0. Restoring that 0 leaves the port at 0 A. Same rule,
      # applied to the same node class: record the value only if it is usable.
      for f in $GP; do
        snap_add "$f"
        _gv="$(rd "$f" | sed -n '1p')"
        case "$f" in
          */current_max) case "${_gv:-x}" in ''|0) continue;; esac ;;
        esac
        printf '%s\t%s\n' "$f" "$_gv" >> "$BK/grp.tsv"
      done
      LASTW_P=pixel-group; LASTW_L=pixel-group
      for f in $GP; do wr "$f" 0; done
      hold_probe; ghit=0
      if [ "$SAMP_LAST" = 0 ] && [ "$SAMP_N" -lt 3 ]; then
        k="$(classify_held)"; log "  pixel-group[$gn current paths -> 0] -> last=$CL HELD-15s [$k]"
        gl=""; for f in $GP; do gl="$gl$f 5000000 0 "; done
        route_hit "$k" "pixel-group($gn paths)" "$gl($k, GROUPED: one ctrl-files line, all paths together)" && ghit=1
      elif [ "$SAMP_FIRST" = 0 ] && [ "$SAMP_LAST" = 1 ]; then
        REASSERT="$REASSERT|pixel-group"; log "  pixel-group[$gn paths] -> DROPPED-THEN-RESUMED [no-hold]"
      else
        log "  pixel-group[$gn current paths -> 0] -> last=$CL [no effect]"
      fi
      while IFS="	" read -r f v; do [ -n "$f" ] && wr "$f" "$v"; done < "$BK/grp.tsv"
      [ "$ghit" = 1 ] && resume_check "pixel-group($gn paths)" || sleep 1
    fi
  fi
  cz=0; _lz=${LIVE_N:-0}
  for d in $PSY/*; do
    [ "$cz" -ge "$MAX_CURR" ] && break
    dn="${d##*/}"
    case "$dn" in battery|usb|ac|dc|main|main-charger|mainchg|gccd|wireless|mtk*|smb*|rt9*|bbc) :;; *) continue;; esac
    for nm in constant_charge_current constant_charge_current_max; do
      [ "$cz" -ge "$MAX_CURR" ] && break
      f="$d/$nm"; ex "$f" || continue
      case "$f" in *parallel*|*bq[0-9]*current_max*) continue;; esac
      cv="$(read1 "$f")"
      case "$cv" in ''|0|*[!0-9]*) continue;; esac
      test_switch "fcc-zero $f" "$f" "$cv" 0
      cz=$((cz+1))
    done
  done
  log "  -> tested $(( ${LIVE_N:-0} - _lz )) of $cz battery-FCC current cut(s) (input-side current limits skipped: 0 can mean 'unlimited' on some kernels)"
  if ex "$PSY/battery/charge_control_limit" && ex "$PSY/battery/charge_control_limit_max" && ! over; then
    cclnow="$(read1 "$PSY/battery/charge_control_limit")"; cclmax="$(read1 "$PSY/battery/charge_control_limit_max")"
    case "$cclmax" in ''|*[!0-9]*) :;; *) if [ "$cclmax" -gt 0 ] 2>/dev/null && [ "$cclmax" != "$cclnow" ]; then
      test_switch "charge_control_limit=$cclmax" "$PSY/battery/charge_control_limit" "$cclnow" "$cclmax"
    fi;; esac
  fi
fi

if [ "$ACTIVE" = 1 ] && [ "${MODE:-quick}" = complete ] && [ "${UNKNOWN:-0}" != 1 ]; then
  _chsw=
  for _csf in /dev/.vr25/acc/ch-switches /data/adb/vr25/acc-data/ch-switches; do [ -f "$_csf" ] && { _chsw="$_csf"; break; }; done
  if [ -n "$_chsw" ]; then
    log ""; stop_check; acc_hold_off
    log "==== LAYER 4c - ACC's own auto-detected switches (complete: test every one ACC knows) ===="
    _ac=0; _la=${LIVE_N:-0}
    while IFS= read -r _cl; do
      over && { log "  [deadline] stop ACC-list tests"; break; }
      [ "$_ac" -ge "$MAX_NEW" ] && { log "  [cap] reached"; break; }
      set -f; set -- $_cl; set +f
      if [ "$#" -gt 3 ] && [ $(( $# % 3 )) -eq 0 ]; then
        over && { log "  [deadline] stop ACC-list tests"; break; }
        _gok=1; _gl=""; true > "$BK/acc_grp.tsv"
        _gi=1
        while [ "$_gi" -le "$#" ]; do
          eval "_gnode=\${$_gi}"
          case "$_gnode" in /*) :;; *) _gnode="$PSY/$_gnode";; esac
          ex "$_gnode" || { _gok=0; break; }
          printf '%s' "$_gnode" | grep -Eiq "$DANGER_RE" && { _gok=0; break; }
          printf '%s' "$_gnode" | grep -Eiq "$SUPERDENY_RE" && { _gok=0; break; }
          _gi=$(( _gi + 3 ))
        done
        if [ "$_gok" = 1 ] && gate; then
          LASTW_P=acc-group; LASTW_L=acc-group; LIVE_N=$(( ${LIVE_N:-0} + 1 ))
          _gn=0
          _gi=1
          while [ "$_gi" -le "$#" ]; do
            eval "_gnode=\${$_gi}"; _gj=$(( _gi + 1 )); _gk=$(( _gi + 2 ))
            eval "_gon=\${$_gj}"; eval "_gof=\${$_gk}"
            case "$_gnode" in /*) :;; *) _gnode="$PSY/$_gnode";; esac
            snap_add "$_gnode"; printf '%s\t%s\n' "$_gnode" "$(rd "$_gnode" | sed -n '1p')" >> "$BK/acc_grp.tsv"
            _gl="$_gl$_gnode $_gon $_gof "
            wr "$_gnode" "$_gof"; _gn=$(( _gn + 1 ))
            _gi=$(( _gi + 3 ))
          done
          hold_probe; _ghit=0
          if [ "$SAMP_LAST" = 0 ] && [ "$SAMP_N" -lt 3 ]; then
            _gk2="$(classify_held)"
            log "  [ACC group] $_gn nodes together -> last=$CL HELD [$_gk2]"
            route_hit "$_gk2" "acc-group($_gn nodes)" "$_gl($_gk2, GROUPED: one ctrl-files line, all nodes together)" && _ghit=1
          elif [ "$SAMP_FIRST" = 0 ] && [ "$SAMP_LAST" = 1 ]; then
            REASSERT="$REASSERT|acc-group"; log "  [ACC group] $_gn nodes -> DROPPED-THEN-RESUMED [no-hold]"
          else
            log "  [ACC group] $_gn nodes -> last=$CL [no effect]"
          fi
          while IFS="	" read -r _rf _rv; do [ -n "$_rf" ] && wr "$_rf" "$_rv"; done < "$BK/acc_grp.tsv"
          [ "$_ghit" = 1 ] && resume_check "acc-group($_gn nodes)" || sleep 1
          _ac=$((_ac+1))
        fi
        continue
      fi
      [ "$#" -eq 3 ] || continue
      _cp="$1"; _con="$2"; _cof="$3"
      case "$_cp" in /*) :;; *) _cp="$PSY/$_cp";; esac
      ex "$_cp" || continue
      case "$_cof" in ''|*[!0-9]*) continue;; esac
      grep -qxF "$_cp|$_cof" "$BK/tested" 2>/dev/null && continue
      printf '%s' "$_cp" | grep -Eiq "$DANGER_RE" && continue
      printf '%s' "$_cp" | grep -Eiq "$SUPERDENY_RE" && continue
      printf '%s' "${_cp##*/}" | grep -Eq '_now$' && continue
      test_switch "[ACC] $_cp=$_cof" "$_cp" "$_con" "$_cof"
      _ac=$((_ac+1))
    done < "$_chsw"
    log "  -> tested $(( ${LIVE_N:-0} - _la )) of $_ac switch(es) from ACC's own detected list (not already covered above)"
  fi
fi

log ""
stop_check; acc_hold_off
log "==== LAYER 5 - native level limits (write+readback+engage, + engage-diff observe) ===="
test_level "google charge_stop_level" /sys/devices/platform/google,charger/charge_stop_level /sys/devices/platform/google,charger/charge_start_level
test_level "google(soc) charge_stop_level" /sys/devices/platform/soc/soc:google,charger/charge_stop_level /sys/devices/platform/soc/soc:google,charger/charge_start_level
for f in $(expand_paths "*/batt_full_capacity"); do test_level "samsung $f" "$f" ""; done
test_level "charge_control_end_threshold" "$PSY/battery/charge_control_end_threshold" "$PSY/battery/charge_control_start_threshold"
test_level "lge charge_stop_level" /sys/module/lge_battery/parameters/charge_stop_level ""
test_level "qpnp upper_limit" /sys/module/qpnp_adaptive_charge/parameters/upper_limit "" -1
# VOLTAGE IS NOT A SWITCH, AND DISCOVERY ALREADY SAYS SO.
#
# This probed battery/voltage_max as a candidate and could route it to SUGGEST, while the discovery
# path deliberately denies voltage nodes. The two disagreed, and this side is the wrong one: a
# voltage ceiling left applied is not a slow charge, it is no charge -- a Mi A3 was found flat with
# voltage_max pinned at 3600000 against a 3.9V pack, the charger refusing outright. ACC controls
# voltage through maxChargingVoltage, which has its own apply and release; a switch must be
# something that can be turned off and back on without stranding the pack.
#
# if [ "$ACTIVE" = 1 ] && q_more && [ "${UNKNOWN:-0}" != 1 ] && ex "$PSY/battery/voltage_max" && ! over; then
#   vmo="$(read1 "$PSY/battery/voltage_max")"
#   case "$vmo" in ''|*[!0-9]*) :;; *)
#     cmv="$(vmv)"
#     if [ "$vmo" -ge 3900000 ] 2>/dev/null && [ "$cmv" -ge 3650 ] 2>/dev/null; then
#       vcap=$(( (cmv - 60) * 1000 ))
#       if [ "$vcap" -ge 3500000 ] 2>/dev/null && [ "$vcap" -lt "$vmo" ] 2>/dev/null; then
#         test_switch "voltage-cap battery/voltage_max=$vcap" "$PSY/battery/voltage_max" "$vmo" "$vcap"
#       fi
#     fi ;;
#   esac
# fi

DEFERRED_DONE=0
run_deferred(){
  DEFERRED_DONE=1
  log ""; stop_check; acc_hold_off
  log "==== LAYER 4d - deferred input-cut switches (last resort -- nothing safer held) ===="
  while IFS="	" read -r f onv offv; do stop_check; [ -n "$f" ] && test_switch "$f" "$f" "$onv" "$offv"; done < "$BK/deferred"
}
if [ "$ACTIVE" = 1 ] && [ -s "$BK/deferred" ]; then
  _le_enf="$(level_enf)"
  if [ -z "$BYPASS$CUT$DRAIN$_le_enf$BYPASS_HELD" ]; then
    run_deferred
  else
    log "  (input-cut switches stayed deferred -- a battery-side switch already holds, so the USB input was never disturbed)"
  fi
fi

log ""
log "==== LAYER 6 - discovery (read-only report of all charge-control nodes) ===="
SAFE_RE='charging_enabled|battery_charging_enabled|charge_enabled|charging_enable|enable_charging|enable_charger|input_suspend|battery_input_suspend|op_disable_charge|disable_charging|charge_disable|batt_slate_mode|mmi_charging_enable|smart_charging_interruption|batt_protect_en|night_charging|bypass_charger|disable_charger|charging_suspend_en|charger_control|force_charger_suspend|force_usb_suspend'
n_disc=0
for d in $DDIRS_ALL; do lyr_skip 6 && break; ex "$d" || continue
  for f in $( { if [ "$HAVE_TO" = 1 ]; then timeout "$TO" find -L "$d" -maxdepth 2 -type f 2>/dev/null; else find -L "$d" -maxdepth 2 -type f 2>/dev/null; fi; } | awk '!seen[$0]++' | sed -n '1,400p' ); do
    printf '%s' "$f" | grep -Eiq "$DENY_RE" && continue
    printf '%s' "$f" | grep -Eqi "$NAME_RE" || continue
    grep -qF "$f|" "$DISC" 2>/dev/null && continue
    [ "$n_disc" -ge "$DISC_CAP" ] && break
    v="$(rd "$f" | sed -n '1p' | tr '\t' ' ' | pclean | cut -c1-48)"; w=ro; [ -w "$f" ] && w=RW
    log "  [$w] $f = $v"; printf '%s|%s\n' "$f" "$w" >> "$DISC"; n_disc=$((n_disc+1))
  done
done
log "  -> $n_disc charge-control node(s) on this device"
if [ -s "$DISC" ]; then
  while IFS='|' read -r dpath dw; do
    [ -n "$dpath" ] || continue
    dd="$(dirname "$dpath")"
    case " $DDIRS_ALL " in *" $dd "*) :;; *) DDIRS_ALL="$DDIRS_ALL $dd";; esac
  done < "$DISC"
fi

tested_new=0
if [ "$ACTIVE" = 1 ] && [ -s "$DISC" ]; then
  log ""
  log "  -- LAYER 6b - test NEW *trusted-named* switches ACC's list missed (unknown names are reported, not written) --"
  SUPER_RUN=0; { [ "${UNKNOWN:-0}" = 1 ] || [ "${MODE:-quick}" = complete ] || [ -z "$BYPASS$CUT$DRAIN$(level_enf)$BYPASS_HELD" ]; } && SUPER_RUN=1
  [ "$SUPER_RUN" = 1 ] && [ "${UNKNOWN:-0}" != 1 ] && log "  (SUPER fallback ON: the DB found no switch yet -- testing charge-control candidates that passed the safety filters)"
  while IFS='|' read -r path w; do
    over && { log "  [deadline] stop new tests"; break; }
    [ "$SKIPALL" = 1 ] && break
    [ "$tested_new" -ge "$MAX_NEW" ] && { log "  [cap] MAX_NEW reached"; break; }
    [ "$w" = RW ] || continue
    { [ "${UNKNOWN:-0}" != 1 ] && grep -qxF "$path" "$SNLIST" 2>/dev/null; } && continue
    bn="$(basename "$path")"
    cur="$(rd "$path" | sed -n '1p')"
    bool_like "$cur" || continue
    if q_more && safe_to_write "$path"; then
      off="$(flip_val "$cur")"; [ -n "$off" ] || continue
      grep -qxF "$path|$off" "$BK/tested" 2>/dev/null && continue
      bH="$BYPASS$CUT$DRAIN"
      test_switch "[NEW] $path=$off" "$path" "$cur" "$off"
      [ "$BYPASS$CUT$DRAIN" != "$bH" ] && NEWHITS="$NEWHITS|$path on=$cur off=$off"
      tested_new=$((tested_new+1))
    elif q_more && [ "${SUPER:-1}" = 1 ] && [ "${SUPER_RUN:-0}" = 1 ] && super_safe "$path"; then
      off="$(flip_val "$cur")"; [ -n "$off" ] || continue
      grep -qxF "$path|$off" "$BK/tested" 2>/dev/null && continue
      bH="$BYPASS$CUT$DRAIN"
      test_switch "[SUPER] $path=$off" "$path" "$cur" "$off"
      [ "$BYPASS$CUT$DRAIN" != "$bH" ] && SUPERHITS="$SUPERHITS|$path on=$cur off=$off"
      tested_new=$((tested_new+1))
    elif printf '%s' "$bn" | grep -Eqi 'charg|chg|suspend|enable|disable|bypass|slate|mmi|protect|night' && ! printf '%s' "$path" | grep -Eiq "$DANGER_RE" && ! printf '%s' "$bn" | grep -Eiq "$EFFECT_RE"; then
      flag_observe "$path" "=$cur RW switch-like, name not in trusted set -> NOT written"
    fi
  done < "$DISC"
  log "  -> tested $tested_new trusted new switch(es); flagged ${obs_n:-0} unrecognized candidate(s) for manual review (not written)"
fi

if ! q_more; then
  log ""
  log "  [quick early-exit] a holds-alone bypass / verified %-limit is already proven on this phone --"
  log "                     skipping deep-discovery layers 6f/6c/6d/6e (run with Deep/--complete for the"
  log "                     exhaustive sweep: ACC-list 4c, value-sweep 6f, firmware combos 6c/6d, teaching 6e)."
fi
log ""
log "==== LAYER 6f - value-sweep for numeric charge-cap nodes (single-node numeric discovery; runs after 6b, before 6c) ===="
if [ "$ACTIVE" = 1 ] && q_more && [ -s "$DISC" ]; then
  _f5a_n=0; _f5a_max=4
  while IFS='|' read -r path w; do
    lyr_skip 6f && break
    over && { log "  [deadline] stop value-sweep"; break; }
    [ "$SKIPALL" = 1 ] && break
    [ "$_f5a_n" -ge "$_f5a_max" ] && { log "  [cap] F5a sweep limit reached"; break; }
    [ "$w" = RW ] || continue
    bn="$(basename "$path")"
    case "$bn" in
      *temp*|*therm*) continue;;
      *_limit_max|*_control_limit_max) continue;;
      *_limit|*_level|*_cap|*_max|*_threshold|*current_max|*voltage_max) :;;
      *) continue;;
    esac
    cur="$(rd "$path" | sed -n '1p')"
    bool_like "$cur" && continue
    val_class "$cur" || continue
    if safe_to_write "$path"; then :;
    elif [ "${SUPER:-1}" = 1 ] && super_safe "$path"; then :;
    else continue; fi
    _maxp="${path}_max"
    [ -f "$_maxp" ] || _maxp="${path%/*}/${bn%_*}_max"
    _maxv=""; [ -f "$_maxp" ] && _maxv="$(rd "$_maxp" | sed -n '1p')"
    _f5a_attempt=0; _f5a_per=2
    for _v in "$_maxv" 1; do
      [ "$_f5a_attempt" -ge "$_f5a_per" ] && break
      [ -z "$_v" ] && continue
      val_class "$_v" || continue
      [ "$_v" = "$cur" ] && continue
      case "$bn" in *current*|*voltage*|*constant_charge*|*_fcc*|*_icl*) [ "$_v" = 1 ] && continue;; esac
      grep -qxF "$path|$_v" "$BK/tested" 2>/dev/null && continue
      bH="$BYPASS$CUT$DRAIN"
      test_switch "[F5a] $path=$_v" "$path" "$cur" "$_v"
      _f5a_attempt=$((_f5a_attempt+1))
      [ "$BYPASS$CUT$DRAIN" != "$bH" ] && { SUPERHITS="$SUPERHITS|$path on=$cur off=$_v (value-sweep)"; break; }
    done
    _f5a_n=$((_f5a_n+1))
  done < "$DISC"
  log "  -> swept $_f5a_n numeric-cap candidate(s)"
else
  log "  (skipped: quick mode, or no discovered nodes)"
fi

log ""
EARLY_DONE=0
if have_clean_winner; then EARLY_DONE=1; log ""; log "==== EARLY-EXIT (7.1.7): a clean non-latching switch is already verified -- skipping obscure-node discovery (L6c/6d/6e). All known switches + native limits were tested. Re-run with --unplug (Highest accuracy) or --unknown for the exhaustive sweep. ===="; fi
# A boolean value is not evidence of a charging ABI (calibration and debug
# selectors can also read 0/1). Unknown names remain read-only observations.
log "==== LAYER 6g - unnamed controls (observe only) ===="
log "  Value-only probing disabled: writable 0/1 does not establish charge-control semantics."
log ""
log "==== LAYER 6c - probe GENERATED candidates (learned by WATCHING the firmware) ===="
true > "$GENC"
if [ -s "$SCHG" ]; then
  { [ -s "$SHELD" ] && diff_pairs "$SCHG" "$SHELD" | sed 's/^/6|/'
    [ -s "$SUNP" ] && diff_pairs "$SCHG" "$SUNP" | sed 's/^/4|/'; } 2>/dev/null | sort -t'|' -k1,1nr | awk -F'|' '!seen[$2]++' > "$GENC"
fi
tested_gen=0
if [ "$ACTIVE" = 1 ] && q_more && [ -s "$GENC" ] && [ "${EARLY_DONE:-0}" = 0 ]; then
  while IFS='|' read -r score path von voff; do
    over && { log "  [deadline] stop generated tests"; break; }
    [ "$SKIPALL" = 1 ] && break
    [ "$tested_gen" -ge "$MAX_GEN" ] && { log "  [cap] MAX_GEN reached"; break; }
    [ -n "$path" ] && [ -w "$path" ] || continue
    grep -qxF "$path|$voff" "$BK/tested" 2>/dev/null && continue
    case "$path" in */current_cmd) continue;; esac
    val_class "$von" && val_class "$voff" || continue
    [ "$von" = "$voff" ] && continue
    if ! safe_to_write "$path"; then
      if [ "${SUPER:-1}" = 1 ] && super_safe "$path"; then :; else
        printf '%s' "$path" | grep -Eiq "$DANGER_RE" || printf '%s' "${path##*/}" | grep -Eiq "$EFFECT_RE" || flag_observe "$path" "(firmware-moved, name not in trusted set -> NOT written)"
        continue
      fi
    fi
    src=unplug; [ "$score" = 6 ] && src=engage
    test_switch "[GEN:$src] $path=$voff" "$path" "$von" "$voff"
    case "|$BYPASS|$CUT|$DRAIN|" in *"|[GEN:$src] $path=$voff|"*) GENHITS="$GENHITS|$path on=$von off=$voff (observed: firmware wrote $voff when charging stopped)"; SUPERHITS="$SUPERHITS|$path on=$von off=$voff (firmware-taught)";; esac
    tested_gen=$((tested_gen+1))
  done < "$GENC"
  log "  -> attempted $tested_gen firmware-observed candidate(s)"
else
  if [ -s "$SCHG" ]; then
    log "  (observe ran, but no firmware-toggled candidate passed the filters this run)"
  else
    log "  (no observe data -- no active charging to fingerprint)"
  fi
fi

log ""
log "==== LAYER 6d - COMBO engine (firmware-observed nodes tested TOGETHER) ===="
COMBO="$BK/combo.tsv"
if [ -s "$GENC" ]; then
  while IFS='|' read -r score path von voff; do
    [ -n "$path" ] && [ -w "$path" ] || continue
    { safe_to_write "$path" || { [ "${SUPER:-1}" = 1 ] && super_safe "$path"; }; } || continue
    case "$path" in */current_cmd) continue;; esac
    val_class "$von" && val_class "$voff" || continue
    [ "$von" = "$voff" ] && continue
    grep -qxF "$path" "$BK/combo_seen" 2>/dev/null && continue
    printf '%s\n' "$path" >> "$BK/combo_seen"
    printf '%s\t%s\t%s\n' "$path" "$von" "$voff" >> "$COMBO"
  done < "$GENC"
fi
cn=0; [ -s "$COMBO" ] && cn="$(wc -l < "$COMBO" | tr -d ' ')"
GEN_SINGLE_HIT=0; case "|$BYPASS|$CUT|" in *"[GEN:"*) GEN_SINGLE_HIT=1;; esac
if [ "$ACTIVE" = 1 ] && q_more && [ "$SKIPALL" = 0 ] && [ "$cn" -ge 2 ] 2>/dev/null && [ "$cn" -le 6 ] 2>/dev/null && [ "$GEN_SINGLE_HIT" = 0 ] && ! over && [ "${EARLY_DONE:-0}" = 0 ]; then
  if gate; then
    while IFS="	" read -r p von voff; do snap_add "$p"; done < "$COMBO"
    while IFS="	" read -r p von voff; do wr "$p" "$voff"; done < "$COMBO"
    hold_probe; cheld=0
    if [ "$SAMP_LAST" = 0 ] && [ "$SAMP_N" -lt 3 ]; then
      k="$(classify_held)"
      log "  combo[$cn observed nodes together] -> last=$CL HELD-15s [$k] -- minimizing..."
      minimize_combo "$COMBO"
      if route_hit "$k" "firmware-combo($cn)" "$minimal($k, COMBO learned by watching the firmware -- one grouped ctrl-files line)"; then
        GENHITS="$GENHITS|COMBO: $minimal($k)"; cheld=1
      fi
    elif [ "$SAMP_FIRST" = 0 ] && [ "$SAMP_LAST" = 1 ]; then
      REASSERT="$REASSERT|firmware-combo"; log "  combo[$cn nodes] -> DROPPED-THEN-RESUMED [no-hold]"
    else
      log "  combo[$cn observed nodes together] -> last=$CL [no effect]"
    fi
    while IFS="	" read -r p von voff; do wr "$p" "$von"; done < "$COMBO"
    if [ "$cheld" = 1 ]; then resume_check "firmware-combo($cn)"; else sleep 1; fi
  fi
else
  if [ "$cn" -gt 0 ] 2>/dev/null; then log "  (combo skipped: $cn candidate(s), a single observed switch already worked: $GEN_SINGLE_HIT)"; else log "  (no combo candidates)"; fi
fi

if [ "$ACTIVE" = 1 ] && [ "${MODE:-quick}" = complete ] && [ "$SKIPALL" = 0 ] && ! over \
   && [ -z "${BYPASS_HELD:-}" ] && [ "${cn:-0}" -ge 3 ] && [ "${cheld:-0}" != 1 ] && [ "${EARLY_DONE:-0}" = 0 ]; then
  log ""
  log "  -- LAYER 6d.2 widened pair-sweep (firmware-observed nodes tested in 2-pairs) --"
  if gate; then
    _p_n=0; _p_max=5
    awk -F'\t' 'NR<=4' "$COMBO" > "$BK/combo_top.tsv" 2>/dev/null
    while IFS='	' read -r p1 von1 voff1; do
      while IFS='	' read -r p2 von2 voff2; do
        [ "$p1" = "$p2" ] && continue
        over && break
        [ "$_p_n" -ge "$_p_max" ] && break 2
        [ "$SKIPALL" = 1 ] && break 2
        safe_to_write "$p1" || super_safe "$p1" || continue
        safe_to_write "$p2" || super_safe "$p2" || continue
        bH="$BYPASS$CUT$DRAIN"
        snap_add "$p1"; snap_add "$p2"
        wr "$p1" "$voff1"; wr "$p2" "$voff2"
        hold_probe
        if [ "$SAMP_LAST" = 0 ] && [ "$SAMP_N" -lt 3 ]; then
          k="$(classify_held)"
          log "  pair[$p1=$voff1 + $p2=$voff2] -> last=$CL HELD [$k]"
          if route_hit "$k" "pair-combo($p1+$p2)" "$p1 $von1 $voff1 $p2 $von2 $voff2 ($k, COMBO 2-node pair from firmware-observed set)"; then
            GENHITS="$GENHITS|PAIR-COMBO: $p1+$p2 ($k)"
          fi
        fi
        wr "$p1" "$von1"; wr "$p2" "$von2"; sleep 2
        _p_n=$((_p_n+1))
        [ "$BYPASS$CUT$DRAIN" != "$bH" ] && break 2
      done < "$BK/combo_top.tsv"
    done < "$BK/combo_top.tsv"
    log "  -> tried $_p_n pair(s) from the firmware-observed candidate set"
  fi
fi

if [ "$ACTIVE" = 1 ] && [ "${EARLY_DONE:-0}" = 0 ] && [ -z "$TEACH_P" ] && [ "${MODE:-quick}" = complete ] && ! over && gate; then
  log ""
  log "  (no switch held yet -- trying a name-independent inducer to generate the firmware frame)"
  for _ip in "$BATT/constant_charge_current_max" "$PSY/main/constant_charge_current_max" "$PSY/usb/current_max" "$PSY/main/current_max"; do
    ex "$_ip" || continue; [ -w "$_ip" ] || continue
    super_safe "$_ip" || continue
    _iv="$(rd "$_ip" | sed -n '1p')"; case "$_iv" in ''|0|*[!0-9]*) continue;; esac
    snap_add "$_ip"; wr "$_ip" 0; sleep "$SETTLE"
    if [ "$(chg_now)" = 0 ]; then TEACH_P="$_ip"; TEACH_ON="$_iv"; TEACH_OFF=0; log "    inducer: $_ip=0 stops charging -> generating the firmware frame with it"; wr "$_ip" "$_iv"; sleep 2; break; else wr "$_ip" "$_iv"; sleep 1; fi
  done
fi
log ""
log "==== LAYER 6e - FIRMWARE TEACHING (induce a known cut, learn every co-moving node, test+verify each as its own switch) ===="
_l6e_budget=60; [ "${MODE:-quick}" = complete ] && _l6e_budget=150
[ -n "$TEACH_P" ] && ! over && over_by "$(( 2 * ${SD_SECS:-0} + _l6e_budget + 60 ))" && log "  (skipped: two node snapshots take ~$(( 2 * ${SD_SECS:-0} ))s here, too little scan time is left to teach and still report)"
if [ "$ACTIVE" = 1 ] && [ "${EARLY_DONE:-0}" = 0 ] && q_more && [ "$SKIPALL" = 0 ] && [ -n "$TEACH_P" ] && ex "$TEACH_P" && ! over_by "$(( 2 * ${SD_SECS:-0} + _l6e_budget + 60 ))" && gate; then
  log "  teacher = $TEACH_P (on=$TEACH_ON off=$TEACH_OFF) -- inducing a real charge-stop, then watching every node the firmware moves."
  state_dump "$BK/teach_chg.tsv"
  snap_add "$TEACH_P"; wr "$TEACH_P" "$TEACH_OFF"
  ts=0; while [ "$ts" -lt 10 ] && [ "$(chg_now)" = 1 ]; do sleep 1; ts=$((ts+1)); done
  if [ "$(chg_now)" = 1 ]; then
    log "  (teacher did not stop charging this attempt -- skipping teach; the diff layers above still apply)"
    wr "$TEACH_P" "$TEACH_ON"
  else
    state_dump "$SHELD2" held
    wr "$TEACH_P" "$TEACH_ON"; sleep "$SETTLE"
    tr=0; while [ "$tr" -lt 8 ] && [ "$(chg_now)" = 0 ]; do sleep 2; tr=$((tr+2)); [ "$tr" = 4 ] && defaults_native; done
    diff_pairs "$BK/teach_chg.tsv" "$SHELD2" > "$TEACHC"
    NLEARN="$(wc -l < "$TEACHC" | tr -d ' ')"
    log "  firmware moved $NLEARN node(s) while charging was held off (the learning set):"
    sed -n '1,24p' "$TEACHC" | pclean2 | while read -r l; do log "    ~ $l"; done
    true > "$BK/teach_rank.tsv"
    while IFS='|' read -r tp tcharg theld; do
      [ -n "$tp" ] && [ -w "$tp" ] || continue
      case "$tp" in */current_cmd) continue;; esac
      val_class "$theld" && val_class "$tcharg" || continue
      [ "$theld" = "$tcharg" ] && continue
      grep -qxF "$tp|$theld" "$BK/tested" 2>/dev/null && continue
      if safe_to_write "$tp"; then
        printf '%s\t%s\t%s\t%s\n' "$(rel_score "$tp")" "$tp" "$tcharg" "$theld" >> "$BK/teach_rank.tsv"
      elif [ "${SUPER:-1}" = 1 ] && super_safe "$tp"; then
        printf '%s\t%s\t%s\t%s\n' "$(rel_score "$tp")" "$tp" "$tcharg" "$theld" >> "$BK/teach_rank.tsv"
        log "    [F5c] $tp -> queued for daemon-test (firmware moved it + gate clean)"
      else
        printf '%s' "$tp" | grep -Eiq "$DANGER_RE" || printf '%s' "${tp##*/}" | grep -Eiq "$EFFECT_RE" || flag_observe "$tp" "(firmware-taught, name not in trusted set -> NOT written)"
      fi
    done < "$TEACHC"
    sort -t'	' -k1,1nr "$BK/teach_rank.tsv" > "$BK/teach_sorted.tsv" 2>/dev/null
    true > "$BK/teach_combo.tsv"; TEACHED=0; TBUILT=0
    _l6e_t0=$(date +%s 2>/dev/null)
    while IFS='	' read -r rs tp tcharg theld; do
      over && { log "  [deadline] stop teaching tests"; break; }
      [ "$SKIPALL" = 1 ] && break
      [ "$TEACHED" -ge "$MAX_TEACH" ] && { log "  [cap] MAX_TEACH reached"; break; }
      _l6e_now=$(date +%s 2>/dev/null); [ -n "$_l6e_t0" ] && [ "$(( _l6e_now - _l6e_t0 ))" -ge "$_l6e_budget" ] && { log "  [time-box] L6e ${_l6e_budget}s budget reached after $TEACHED node(s)"; break; }
      grep -qxF "$tp|$theld" "$BK/tested" 2>/dev/null && continue
      gate || break
      bH="$BYPASS$CUT$DRAIN"
      test_switch "[LEARN r$rs] $tp=$theld" "$tp" "$tcharg" "$theld"
      TEACHED=$((TEACHED+1))
      if [ "$BYPASS$CUT$DRAIN" != "$bH" ]; then
        LEARNED="$LEARNED|$tp on=$tcharg off=$theld (firmware-taught + independently verified ALONE)"
        TBUILT=$((TBUILT+1))
      else
        printf '%s\t%s\t%s\n' "$tp" "$tcharg" "$theld" >> "$BK/teach_combo.tsv"
      fi
    done < "$BK/teach_sorted.tsv"
    log "  -> taught+tested $TEACHED node(s); $TBUILT verified as an independent working switch"
    lc=0; [ -s "$BK/teach_combo.tsv" ] && lc="$(wc -l < "$BK/teach_combo.tsv" | tr -d ' ')"
    if [ "$lc" -ge 2 ] 2>/dev/null && [ "$lc" -le 6 ] 2>/dev/null && ! over && gate; then
      log "  $lc taught node(s) moved with the cut but did not stop charging alone -- testing them TOGETHER (building a combo switch)..."
      while IFS='	' read -r p von voff; do snap_add "$p"; done < "$BK/teach_combo.tsv"
      while IFS='	' read -r p von voff; do wr "$p" "$voff"; done < "$BK/teach_combo.tsv"
      hold_probe; tcheld=0
      if [ "$SAMP_LAST" = 0 ] && [ "$SAMP_N" -lt 3 ]; then
        k="$(classify_held)"
        log "  teach-combo[$lc] -> HELD [$k] -- minimizing to the essential line(s)..."
        minimize_combo "$BK/teach_combo.tsv"
        if route_hit "$k" "teach-combo($lc)" "$minimal($k, BUILT from firmware-taught co-moving nodes -- one grouped ctrl line)"; then
          BUILT="$BUILT|$minimal($k)"; tcheld=1
        fi
      else
        log "  teach-combo[$lc] -> no hold (those nodes were effects, not causes)"
      fi
      while IFS='	' read -r p von voff; do wr "$p" "$von"; done < "$BK/teach_combo.tsv"
      [ "$tcheld" = 1 ] && resume_check "teach-combo($lc)" || sleep 1
    fi
  fi
else
  if [ -z "$TEACH_P" ]; then log "  (no confirmed switch yet to teach from -- the engine needs one working CUT/level switch to induce + learn; none confirmed above)"
  elif [ "$ACTIVE" = 0 ]; then log "  (skipped -- active tests are off this run)"
  else log "  (skipped -- charging not active right now / deadline)"; fi
fi

log ""
log "==== LAYER 7 - inventory + Android view + ACC internals ===="
for d in $PSY/*; do
  log "  supply: ${d##*/}  type=$(read1 "$d/type")  online=$(read1 "$d/online")  present=$(read1 "$d/present")  status=$(rd "$d/status" | sed -n '1p' | pclean)"
done
log "  battery uevent (charge keys):"
rd "$BATT/uevent" | grep -E 'POWER_SUPPLY_(NAME|STATUS|HEALTH|CHARGE_TYPE|CAPACITY|CURRENT_NOW|CONSTANT_CHARGE|INPUT_|VOLTAGE_MAX|BATT_)' | sed -n '1,20p' | pclean2 | while read -r l; do log "    $l"; done
if command -v dumpsys >/dev/null 2>&1; then
  log "  Android (dumpsys battery):"
  dumpsys battery 2>/dev/null | sed -n '2,12p' | pclean2 | while read -r l; do log "    $l"; done
fi
if command -v logcat >/dev/null 2>&1; then
  log "  logcat (battery/charge events, last 20):"
  { if [ "$HAVE_TO" = 1 ]; then timeout "$TO" logcat -d -t 400 2>/dev/null; else logcat -d -t 400 2>/dev/null; fi; } | grep -iE 'charg|battery|BatteryService|healthd|power_supply' | grep -vE 'SHELLOUT|input_focus|NotificationListener|auditd' | tail -20 | cut -c1-160 | pclean2 | while read -r l; do log "    $l"; done
  log "  logcat events buffer (battery, last 10):"
  { if [ "$HAVE_TO" = 1 ]; then timeout "$TO" logcat -d -b events -t 200 2>/dev/null; else logcat -d -b events -t 200 2>/dev/null; fi; } | grep -iE 'battery|power|charg' | grep -vE 'SHELLOUT|input_focus|NotificationListener|auditd' | tail -10 | cut -c1-160 | pclean2 | while read -r l; do log "    $l"; done
fi
for al in /dev/.vr25/acc/accd-*.log; do
  ex "$al" || continue
  log "  ACC daemon log tail ($al):"
  tail -20 "$al" 2>/dev/null | cut -c1-160 | pclean2 | while read -r l; do log "    $l"; done
  break
done
if [ -n "$ACCV" ]; then
  acc_cs="$(grep '^chargingSwitch=' /data/adb/vr25/acc-data/config.txt 2>/dev/null)"
  log "  ACC charging_switch: $acc_cs"
  ACC_SW_NOW="$(printf '%s' "$acc_cs" | sed -n 's/^chargingSwitch=(*//;s/).*//p' | awk '{print $1}')"
  ACC_SW_NOW_FULL="$(printf '%s' "$acc_cs" | sed -n 's/^chargingSwitch=(*//;s/).*//p' | sed 's/ *-- *$//; s/^ *//; s/ *$//')"
  log "  ACC ch-switches (what ACC auto-detected):"
  sed -n '1,40p' /dev/.vr25/acc/ch-switches 2>/dev/null | pclean2 | while read -r l; do log "    $l"; done
  log "  ACC session blacklist: $(cat /dev/.vr25/acc/.sw-blacklist 2>/dev/null | tr '\n' ';')"
  log "  ACC working-switches.log:"
  sed -n '1,20p' /data/adb/vr25/acc-data/logs/working-switches.log 2>/dev/null | pclean2 | while read -r l; do log "    $l"; done
  ACC_IDLE="$(sed -n 's/^\[i\] *//p' /data/adb/vr25/acc-data/logs/working-switches.log 2>/dev/null | awk '{print $1}' | tr '\n' ' ')"
  ACC_DRAIN="$(sed -n 's/^\[d\] *//p' /data/adb/vr25/acc-data/logs/working-switches.log 2>/dev/null | awk '{print $1}' | tr '\n' ' ')"
  ACC_IDLE1="$(sed -n 's/^\[i\] *//p' /data/adb/vr25/acc-data/logs/working-switches.log 2>/dev/null | sed -n '1p' | sed 's/ {.*//')"
  ACC_DRAIN1="$(sed -n 's/^\[d\] *//p' /data/adb/vr25/acc-data/logs/working-switches.log 2>/dev/null | sed -n '1p' | sed 's/ {.*//')"
  log "  ACC write.log tail:"
  tail -15 /data/adb/vr25/acc-data/logs/write.log 2>/dev/null | pclean2 | while read -r l; do log "    $l"; done
fi

log ""
# Verdict
log "############ VERDICT ############"
[ -n "$WARN" ] && [ "${DEBUG:-0}" = 1 ] && { log "WARNINGS:$WARN"; log ""; }
if [ "$ACTIVE" = 0 ]; then
  log "INCONCLUSIVE: active hold-tests skipped (see warnings). Re-run plugged in, battery 40-80%."
  log "Discovery + level-limit write/readback above still show what this phone exposes."
  [ "$CUR_FROZEN" = 1 ] && log "Note: current_now is frozen on this ROM; blind verification needs the charger actively charging (status=Charging) at 40-80%."
  if [ -n "$(level_writable)" ]; then
    log ""
    log "GOOD NEWS: a native firmware charge-limit node is present and accepts values (Pixel/Samsung style):"
    level_writable | while read -r l; do log "     - $l"; done
    log "  -> ACC can almost certainly cap charging on this phone. Re-run plugged in (40-80%) to confirm enforcement."
  fi
elif [ -n "$(level_flat)" ]; then
  log "YES (BEST): native firmware level-limit works, enforcement confirmed -- the most reliable cap (firmware can't overshoot); ACC drives it and the battery holds flat."
  level_flat | while read -r l; do log "     - $l"; done
elif [ -n "${BYPASS_HELD:-}" ]; then
  log "YES (BEST bypass): verified-held TRUE BYPASS -- battery idle while the charger powers the phone, and it held through the long re-arm/leak test (no creep, no fake-idle). Gentlest on the battery with cut-grade reliability, so it is preferred over an unclassified charge stop here."
  printf '%s\n' "$BYPASS_HELD" | tr '|' '\n' | sed '/^$/d' | while read -r l; do log "     - $l"; done
elif [ -n "$BYPASS" ]; then
  log "YES: TRUE BYPASS -- battery idle, charger powers the phone (gentlest on the battery), sustained ~15s. NOT leak-verified this run: charge-pump phones can fake idle while still feeding, so re-run the long test to promote it to verified-held. Prefer a leak-verified charge stop when one is listed below."
  printf '%s\n' "$BYPASS" | tr '|' '\n' | sed '/^$/d' | while read -r l; do log "     - $l"; done
elif [ -n "$CUT" ]; then
  if [ "$BLINDV" = 1 ]; then
    log "YES (blind-verified): charging STOPS when the switch engages -- confirmed by charging-state + charge_type + voltage, then resumes on re-enable. (current_now is frozen on this ROM, so it was not used.)"
  else
    log "YES: CUT candidate stopped charging during the initial hold. Finalist hold and resume verification below determines whether to recommend it."
  fi
  printf '%s\n' "$CUT" | tr '|' '\n' | sed '/^$/d' | while read -r l; do log "     - $l"; done
elif [ -n "$(level_enf)" ]; then
  log "PARTIAL: the native firmware level-limit is enforced, but it holds by DRAINING the battery while plugged, so the level slowly falls and recharges."
  level_enf | while read -r l; do log "     - $l"; done
elif [ -n "$DRAIN" ]; then
  log "PARTIAL: only switches that DISCHARGE while plugged hold. Usable but battery drains slowly when capped."
  printf '%s\n' "$DRAIN" | tr '|' '\n' | sed '/^$/d' | while read -r l; do log "     - $l"; done
elif [ -n "$(level_writable)" ]; then
  log "MAYBE: native limit node ACCEPTS values but enforcement not observed at this SOC. Likely works at the real threshold (Pixel/Samsung)."
  level_writable | while read -r l; do log "     - $l"; done
elif [ -n "$THROTTLE" ]; then
  log "MAYBE: only THROTTLE nodes responded (reduce, not stop). ACC may not hold a hard limit."
elif [ -n "$ACC_IDLE1$ACC_DRAIN1" ]; then
  log "Tester found no switch hold THIS run, BUT ACC's own history has a verified switch -- see RECOMMENDED below. Re-run plugged at 40-80% to confirm it fresh."
else
  log "NO usable switch -- charge control is firmware-locked (e.g. Xiaomi HyperOS). Needs a custom kernel."
fi
log ""
log "---- Can the phone run on the cable WITHOUT charging the battery? ----"
if [ -n "$BYPASS" ]; then
  log "  YES (lowest wear): TRUE BYPASS -- charger powers the phone directly, battery stays IDLE (no charge, no discharge). Gentlest on the battery, though a leak-verified charge stop is the more reliable cap (see RECOMMENDED)."
elif [ -n "$(level_flat)" ]; then
  log "  NATIVE LIMIT: the firmware stopped charging at the limit; charger-powered battery idle was not separately established."
elif [ -n "$CUT" ]; then
  log "  UNCONFIRMED: charging stopped, but charger-powered battery idle was not established. CUT is a charge-stop category, not proof of input-power removal."
elif [ -n "$DRAIN$(level_enf)" ]; then
  log "  DRAIN: the battery discharges while plugged. This does not establish whether charger input is absent or insufficient."
elif [ "$ACTIVE" = 0 ]; then
  log "  UNKNOWN: charge tests were skipped (plug in at 40-80% and re-run to find out)."
else
  log "  NO: could not confirm the phone runs on the cable without charging the battery."
fi
log "---------------------------------------------------------------------"
[ -n "$REASSERT" ] && { log ""; log "*** REJECTED (dropped current briefly then firmware RE-ENABLED -> would OVERCHARGE, NOT recommended):"; printf '%s\n' "$REASSERT" | tr '|' '\n' | sed '/^$/d' | while read -r l; do log "     x $l"; done; }
[ -n "$NEWHITS" ] && { log ""; log "*** NEW WORKING NODE(S) ACC's list missed -- ADD THESE:"; printf '%s\n' "$NEWHITS" | tr '|' '\n' | sed '/^$/d' | while read -r l; do log "   $l"; done; }
[ -n "$GENHITS" ] && { log ""; log "*** FIRMWARE-OBSERVED WORKING NODE(S) (found by WATCHING, no name-list) -- ADD THESE:"; printf '%s\n' "$GENHITS" | tr '|' '\n' | sed '/^$/d' | while read -r l; do log "   $l"; done; }
[ -n "$LEARNED" ] && { log ""; log "*** FIRMWARE-TAUGHT WORKING NODE(S) (induced a REAL cut, watched the firmware, each VERIFIED ALONE) -- ADD THESE:"; printf '%s\n' "$LEARNED" | tr '|' '\n' | sed '/^$/d' | while read -r l; do log "   $l"; done; }
[ -n "$BUILT" ] && { log ""; log "*** BUILT COMBO SWITCH(ES) (firmware-taught nodes that only hold TOGETHER, minimized + verified):"; printf '%s\n' "$BUILT" | tr '|' '\n' | sed '/^$/d' | while read -r l; do log "   $l"; done; }
[ -n "$OBSERVED_ONLY" ] && { log ""; log "*** UNKNOWN switch-like candidates (firmware moved them, or they look switch-like, but the NAME is not in our DB -> READ-only, NEVER written). PLEASE PASTE THESE BACK TO US so we can verify + add the real ones to the DB for your phone: ***"; printf '%s\n' "$OBSERVED_ONLY" | tr '|' '\n' | sed '/^$/d' | while read -r l; do log "   ? $l"; done; }
[ -n "$ADDLINES" ] && { log ""; log "==== READY-TO-ADD ctrl-files.sh lines (verified <path> <on> <off>) ===="; printf '%s\n' "$ADDLINES" | sed '/^$/d' | while read -r l; do log "  $l"; done; }
pick1(){ local pbf; printf '%s' "$1" | sed 's/^|//' | cut -d'|' -f1; }
pick_best(){ pbf="$BK/pickbest"; printf '%s\n' "$1" | tr '|' '\n' | sed '/^$/d' > "$pbf" 2>/dev/null
  pb_first=; pb_pick=
  while IFS= read -r pb_c; do
    [ -n "$pb_c" ] || continue
    [ -z "$pb_first" ] && pb_first="$pb_c"
    case "|$STUCKS|" in *"|$pb_c|"*) continue;; esac
    pb_pick="$pb_c"; break
  done < "$pbf"
  printf '%s' "${pb_pick:-$pb_first}"; }
is_clean(){ case "|$STUCKS|" in *"|$1|"*) return 1;; esac
  case "$RESUMES" in *"|$1=after-reset"*|*"|$1=after-rekick"*|*"|$1=SLOW"*|*"|$1=STUCK"*|*"|$1=UNKNOWN"*) return 1;; esac
  return 0; }
pick_clean(){ pcf="$BK/pickclean"; printf '%s\n' "$1" | tr '|' '\n' | sed '/^$/d' > "$pcf" 2>/dev/null
  pc_pick=
  while IFS= read -r pc_c; do [ -n "$pc_c" ] || continue; is_clean "$pc_c" && { pc_pick="$pc_c"; break; }; done < "$pcf"
  printf '%s' "$pc_pick"; }
is_usable(){ case "|$STUCKS|" in *"|$1|"*) return 1;; esac
  case "$RESUMES" in *"|$1=STUCK"*) return 1;; esac
  return 0; }
pick_usable(){ local l puf; puf="$BK/pickusable"; printf '%s\n' "$1" | tr '|' '\n' | sed '/^$/d' > "$puf" 2>/dev/null
  pu_pick=
  _pu_ha(){ case "$(awk -F'\t' -v l="$1" '$1==l{v=$2} END{print v}' "$BK/stab" 2>/dev/null)" in daemon-held|leaky) return 1;; *) return 0;; esac; }
  _pu_pref(){ _pp=0
    case "$1" in *mmi_charging_enable*|*battery_charging_enabled*|*charging_enabled*|*charge_enabled*) _pp=2;; esac
    [ -n "${ACC_SW_NOW:-}" ] && case "$1" in *"$ACC_SW_NOW"*) _pp=$(( _pp + 3 ));; esac
    printf '%s' "$_pp"; }
  for _pu_pass in haok ha ok any; do
    _pu_best=-1
    while IFS= read -r pu_c; do [ -n "$pu_c" ] || continue
      is_usable "$pu_c" || continue
      _pu_ok=0
      case "$_pu_pass" in
        haok) _pu_ha "$pu_c" && case "$RESUMES" in *"|$pu_c=OK"*) _pu_ok=1;; esac;;
        ha)   _pu_ha "$pu_c" && _pu_ok=1;;
        ok)   case "$RESUMES" in *"|$pu_c=OK"*) _pu_ok=1;; esac;;
        any)  _pu_ok=1;;
      esac
      [ "$_pu_ok" = 1 ] || continue
      _pu_p="$(_pu_pref "$pu_c")"
      [ "$_pu_p" -gt "$_pu_best" ] 2>/dev/null && { pu_pick="$pu_c"; _pu_best="$_pu_p"; }
    done < "$puf"
    [ -n "$pu_pick" ] && break
  done
  printf '%s' "$pu_pick"; }
cfg_lookup(){ _clr="$(awk -F'\t' -v l="$1" '$4==l && $2!="-" && $2!="" {print $2; exit}' "$REG" 2>/dev/null)"
  [ -z "$_clr" ] || { printf '%s' "$_clr"; return; }
  clp="$(label_path "$1")"; [ -n "$clp" ] || return
  _clr="$(printf '%s\n' "$ADDLINES" | sed 's/^[ 	]*//' | grep -F "$clp " | sed -n '1p' | sed 's/ (.*$//')"
  [ -n "$_clr" ] || { _clb="${clp##* }"; _clb="${_clb##*/}"; [ -n "$_clb" ] && _clr="$(printf '%s\n' "$ADDLINES" | sed 's/^[ 	]*//' | grep -E "/${_clb}( |$)" | sed -n '1p' | sed 's/ (.*$//')"; }
  printf '%s' "$_clr"; }

acc_current(){
  _accsw="$(grep -m1 '^chargingSwitch=' /data/adb/vr25/acc-data/config.txt 2>/dev/null | sed -e 's/^chargingSwitch=(//' -e 's/).*$//' -e 's/  *--$//')"
  [ -n "$_accsw" ] || _accsw="$(sed -n '1p' /data/adb/vr25/acc-data/.last-good-switch 2>/dev/null)"
  [ -n "$_accsw" ] || return 0
  _acccls=cut
  case "$_accsw" in
    *charge_stop_level*|*charge_control_limit*|*batt_full_capacity*) _acccls=level;;
    *current_max*|*constant_charge_current*|*input_current*)         _acccls=current-cap;;
    *night_charging*|*store_mode*|*bms*charge_disable*)              _acccls=bypass;;
  esac
  printf 'acc_current_switch=%s\nacc_current_class=%s\n' "$_accsw" "$_acccls"; }

emit_alts(){
  _an=0; [ -s "$REG" ] || { printf 'alt_count=0\n'; return; }
  _TAB="$(printf '\t')"; _seen="|"
  while IFS="$_TAB" read -r _cls _ctrl _stab _lbl; do
    [ -n "$_ctrl" ] && [ "$_ctrl" != - ] || continue
    [ "$_lbl" = - ] && _lbl=
    [ -n "$_lbl" ] && [ "$_lbl" = "$RECO_LBL" ] && continue
    [ -n "$SUGGEST" ] && [ "$_ctrl" = "$SUGGEST" ] && continue
    case "$_seen" in *"|$_ctrl|"*) continue;; esac
    _seen="$_seen$_ctrl|"
    _an=$((_an+1))
    _res=na; case "$RESUMES" in *"|$_lbl=STUCK"*) _res=stuck;; *"|$_lbl=UNKNOWN"*) _res=unknown;; *"|$_lbl=after-reset"*) _res=after-reset;; *"|$_lbl=after-rekick"*) _res=after-rekick;; *"|$_lbl=SLOW"*) _res=slow;; *"|$_lbl=OK"*) _res=ok;; esac
    _lat=no; case "|$STUCKS|" in *"|$_lbl|"*) _lat=yes;; esac; [ "$_stab" = leaky ] && _lat=yes
    case "$_cls" in
      native-accepts) _cf=accepts;;
      *) case "$_stab" in
           leaky|reassert) _cf=unstable;; inconclusive) _cf=needs-recheck;;
           *) _lo=0; case "|${LONGOK:-}|" in *"|$_lbl|"*) _lo=1;; esac; _cf="$(pump_conf verified "$_cls" "${DRVS:-}" "$_lo")";;
         esac;;
    esac
    _cf="$(conf_resume "$_cf" "$_cls" "$_res")"
    printf 'alt%s_switch=%s\nalt%s_class=%s\nalt%s_conf=%s\nalt%s_stability=%s\nalt%s_resume=%s\nalt%s_latch=%s\nalt%s_note=%s\n' \
      "$_an" "$_ctrl" "$_an" "$_cls" "$_an" "$_cf" "$_an" "$_stab" "$_an" "$_res" "$_an" "$_lat" "$_an" "$(note_for "$_cls")"
  done < "$REG"
  printf 'alt_count=%s\n' "$_an"; }

le_enf="$(level_enf | sed -n '1p')"
LVL_BY_ACC=0
if [ -z "$le_enf" ]; then
  _lvlacc="$(level_writable | sed -n '1p' | sed 's/(accepts)$//')"
  if [ -n "$_lvlacc" ]; then
    _accnow="$(grep -m1 '^chargingSwitch=' /data/adb/vr25/acc-data/config.txt 2>/dev/null | sed -e 's/^chargingSwitch=(//' -e 's/).*$//')"
    case "$_accnow" in
      *charge_stop_level*|*charge_control_limit*|*batt_full_capacity*|*pcap*)
        le_enf="$_lvlacc"; LVL_BY_ACC=1
        [ -n "$CFG_LEVEL" ] || case "$_accnow" in
          *pcap*) CFG_LEVEL="$(printf '%s' "$_accnow" | sed 's/ --$//')" ;;
        esac
        ;;
    esac
  fi
fi
# Recommendation
compute_reco(){
  local la rb rbh rc rdr rt
RECO=none; RECO_LATCH=0; RECO_LBL=; RECO_CLS=
rb="$(pick_usable "$BYPASS")"; rc="$(pick_usable "$CUT")"; rdr="$(pick_usable "$DRAIN")"; rt="$(pick_usable "$THROTTLE")"
rbh="$(pick_usable "${BYPASS_HELD:-}")"
_reco="$(reco_pick "$(lvl_pick "$le_enf" "$rbh$rc$rb")" "$rbh" "$rc" "$rb" "$rdr" "" "$rt")"
if [ -n "$_reco" ]; then
  RECO_LBL="$(_lblof "$_reco")"
  RECO_CLS="$(_clsof "$_reco")"
  case "$RECO_CLS" in
    native-level) [ "${LVL_BY_ACC:-0}" = 1 ] && RECO="$RECO_LBL (native level limit, confirmed in use by ACC)" || RECO="$RECO_LBL (native level limit)"
                  [ -n "$(lvl_pick "$RECO_LBL" x)" ] || RECO="$RECO_LBL (native level limit, discharges while plugged)";;
    cut)          RECO="$RECO_LBL (CUT)";;
    bypass)       RECO="$RECO_LBL (BYPASS)";;
    drain)        RECO="$RECO_LBL (CUT, discharges while plugged)";;
    throttle)     RECO="$RECO_LBL (throttle only)";;
  esac
fi
if [ -z "$RECO_LBL" ]; then
  if [ -n "$BYPASS$CUT$DRAIN" ]; then
    RECO_LATCH=1
    if [ -n "$CUT" ]; then RECO_LBL="$(pick1 "$CUT")"; RECO="$RECO_LBL (CUT, but LATCHES -- needs re-arm)"
    elif [ -n "$BYPASS" ]; then RECO_LBL="$(pick1 "$BYPASS")"; RECO="$RECO_LBL (BYPASS, but LATCHES -- needs re-arm)"
    else RECO_LBL="$(pick1 "$DRAIN")"; RECO="$RECO_LBL (CUT/drain, but LATCHES -- needs re-arm)"; fi
  else
    la="$(level_writable | sed -n '1p')"
    [ -n "$la" ] && { RECO="$la (native level limit, accepts values -- re-run at the real threshold to confirm enforcement)"; RECO_LBL="$la"; }
  fi
fi
if [ "$RECO" = none ] && [ -n "$ACC_IDLE1$ACC_DRAIN1" ]; then
  if [ -n "$ACC_IDLE1" ]; then ACC_FALLBACK="$ACC_IDLE1"; RECO="${ACC_IDLE1%% *} (ACC-verified IDLE from ACC's own history -- tester found no hold this run)"; RECO_LBL="${ACC_IDLE1%% *}"; RECO_CLS=bypass
  else ACC_FALLBACK="$ACC_DRAIN1"; RECO="${ACC_DRAIN1%% *} (ACC-verified drain from ACC's own history -- tester found no hold this run)"; RECO_LBL="${ACC_DRAIN1%% *}"; RECO_CLS=drain; fi
fi
ACC_DEFER=0; _real_found=; [ -n "${BYPASS}${CUT}${DRAIN}${le_enf}" ] && _real_found=1
_dacc="$(defer_to_acc "$_real_found" "${ACC_SW_NOW:-}" "${STUCKS:-}" "${REASSERT:-}")"
if [ -n "$_dacc" ]; then
  ACC_DEFER=1; RECO_LBL="$_dacc"
  RECO="$_dacc (ACC-confirmed BYPASS -- ACC already runs this switch on this phone; the tester could not independently confirm a hard switch in this fast mode. Run Highest-accuracy/--unplug to verify with a current anchor.)"
fi

SUGGEST=
[ "${ACC_DEFER:-0}" = 1 ] && RECO_CLS=bypass
if [ "${ACC_DEFER:-0}" = 1 ] && [ -n "${ACC_SW_NOW_FULL:-}" ]; then SUGGEST="$ACC_SW_NOW_FULL"
elif [ -n "$RECO_LBL" ]; then SUGGEST="$(cfg_lookup "$RECO_LBL")"; fi
if [ -z "$SUGGEST" ]; then
  _sg_was="$RECO_LBL"
  if [ -n "$le_enf" ] && [ -n "$CFG_LEVEL" ]; then SUGGEST="$CFG_LEVEL"
  elif [ -n "${BYPASS_HELD:-}" ] && [ -n "$CFG_BYPASS" ]; then SUGGEST="$CFG_BYPASS"; RECO_LBL="$(pick1 "$BYPASS")"; RECO_CLS=bypass
  elif [ -n "$BYPASS" ] && [ -n "$CFG_BYPASS" ]; then SUGGEST="$CFG_BYPASS"; RECO_LBL="$(pick1 "$BYPASS")"; RECO_CLS=bypass
  elif [ -n "$CUT" ] && [ -n "$CFG_CUT" ]; then SUGGEST="$CFG_CUT"; RECO_LBL="$(pick1 "$CUT")"; RECO_CLS=cut
  elif [ -n "$DRAIN" ] && [ -n "$CFG_DRAIN" ]; then SUGGEST="$CFG_DRAIN"; RECO_LBL="$(pick1 "$DRAIN")"; RECO_CLS=drain
  elif [ -n "$ACC_FALLBACK" ]; then SUGGEST="$ACC_FALLBACK"
  fi
  if [ -n "$RECO_LBL" ] && [ "$RECO_LBL" != "$_sg_was" ]; then
    FS_DEMOTED=1
    RECO="$RECO_LBL ($RECO_CLS -- picked over '$_sg_was', which could not be turned into a pinnable config line)"
  fi
fi
}
settle_reco(){
  while :; do
    while [ -n "$RECO_LBL" ] && [ "$RECO_LATCH" = 0 ]; do
      case "$RECO_CLS" in native-level|cut|bypass|drain) ;; *) break;; esac
      _fs_sug="${SUGGEST%%" ("*}"
      finalist_stress "$RECO_LBL" "$_fs_sug" "$RECO_CLS" && return 0
      _fsr=$(( _fsr + 1 )); FS_DEMOTED=1
      compute_reco
    done
    [ -z "$RECO_LBL" ] && [ "${ACTIVE:-1}" = 1 ] && [ "${DEFERRED_DONE:-0}" = 0 ] && [ -s "$BK/deferred" ] || return 0
    log "  (every finalist failed the stress test -- testing the deferred input-cut switches before giving up)"
    run_deferred
    compute_reco
  done
}
compute_reco
_fsr=0
settle_reco

log ""
log "############ DECODED: WHAT IS GOING ON IN THIS PHONE ############"
np=0; for o in $(online_f); do case "$(read1 "$o")" in 1) np=$((np+1));; esac; done
log "  charge architecture: $np energized charger path(s); drivers:${DRVS:- unknown}"
vmax="$(rd "$BATT/uevent" | sed -n 's/^POWER_SUPPLY_VOLTAGE_MAX=//p' | sed -n '1p' | tr -dc '0-9')"
[ -n "$vmax" ] && log "  native charge ceiling: VOLTAGE_MAX=${vmax} uV (firmware float/termination voltage -- the natural 100% point)"
log "  current reporting: $UNIT, charging reads $([ "$CHGDIR" = p ] && echo POSITIVE || echo NEGATIVE) (confidence $SIGN_CONF)$([ "$CUR_FROZEN" = 1 ] && echo "  -- SENSOR FROZEN at $RAW; proof done BLIND via status/charge_type/voltage")"
[ -n "$VOLTF" ] && log "  voltage: $(vmv) mV now (baseline V0=${V0}mV, noise +/-${VNOISE}mV, blind cut-threshold ${VDROP}mV)"
log "  verification method: $([ "$BLINDV" = 1 ] && echo "BLIND (charging-state + charge_type + voltage)" || echo "current delta (sensor live)")"
log "  battery now: $(rd $BATT/capacity | sed -n '1p' | pclean)% (started ${CAP}%)  $(( $(batt_temp) / 10 )).$(( $(batt_temp) % 10 ))C  status=$(read_st) (this instant; may read mid re-arm during restore)"
log "  control classes found on this phone:"
log "    native %-limit : $([ -n "$CFG_LEVEL" ] && echo "YES ($CFG_LEVEL)" || { [ -n "$(level_writable)" ] && echo "accepts values (enforcement unproven this run)" || echo no; })"
log "    bypass (idle)  : $([ -n "$BYPASS" ] && echo "YES -- true battery idle, lowest wear" || echo "not proven")"
log "    charge-cut     : $([ -n "$CUT" ] && echo "YES ($(pick1 "$CUT"))" || echo no)"
log "    input-cut/drain: $([ -n "$DRAIN" ] && echo "YES ($(pick1 "$DRAIN")) -- discharges while held" || echo no)"
log "    throttle-only  : $([ -n "$THROTTLE" ] && echo "yes (reduce, not stop)" || echo no)"
rj="$(printf '%s' "$REASSERT" | sed 's/^|//' | tr '|' ',')"
sj="$(printf '%s' "$STUCKS" | sed 's/^|//' | tr '|' ',')"
log "    rejected controls: $([ -n "$REASSERT" ] && echo "REJECTED: $rj" || echo "none seen")"
log "    firmware-taught: $({ [ -n "$LEARNED" ] || [ -n "$BUILT" ] || [ -n "$GENHITS" ]; } && echo "YES -- ${TBUILT} verified-alone from a learned set of ${NLEARN} node(s) (induced+watched); +$OBS_UNPLUG unplug/$OBS_ENGAGE engage diffs" || echo "none this run")"
log "  resume behavior  : $([ -n "$STUCKS" ] && echo "LATCHING switch(es): $sj -- need re-arm strategy" || echo "every working switch resumed cleanly")"

if [ -n "$SUGGEST" ]; then
  log ""
  log "==== SUGGESTED ACC SETUP (tested on THIS phone -- copy-paste) ===="
  log "  acc -s charging_switch=\"$SUGGEST\""
  case "$SUGGEST" in *" pcap") log "  (the literal word 'pcap' here is a percent-cap placeholder tied to your pause_capacity -- leave it as-is; ACC fills in the number.)";; esac
  log "  acc -s pause_capacity=75 resume_capacity=70"
  log "  acc -s cooldown_temp=45 max_temp=50 resume_temp=40"
  [ -n "$BYPASS" ] && log "  acc -s prioritize_batt_idle_mode=true   # this phone supports bypass (battery idle)"
  case "$SUGGEST" in *google,charger*) log "  note: on this Pixel family ACC 6.5.1+ drives the stop/start pair itself and verifies the hold against the fuel gauge at boot -- expect 'Draining to N%' while it lowers to the limit";; esac
  sugbase="${SUGGEST%% *}"; sugbase="${sugbase##*/}"
  log "  (this pins ACC to the one verified switch -- it will not auto-shift to a broken one)"
  latchw=0; [ "$RECO_LATCH" = 1 ] && latchw=1
  [ -n "$sugbase" ] && case "$STUCKS" in *"$sugbase"*) latchw=1;; esac
  [ "$latchw" = 1 ] && log "  WARNING: this switch LATCHES (no self re-arm) -- add 'acc -s loop_delay=10' and reboot once if charging stays stuck."
fi

log ""
log "==== ACC CROSS-CHECK (tester findings vs ACC's own history) ===="
if [ -n "$ACCV" ]; then
  rbn="${RECO_LBL%% *}"; rbn="${rbn%%=*}"; rbn="${rbn#$PSY/}"
  if [ -n "$rbn" ] && case " $ACC_IDLE $ACC_DRAIN " in *" $rbn "*|*" $PSY/$rbn "*) true;; *) false;; esac; then
    log "  DOUBLE-CONFIRMED: ACC's own working-switches log already lists '$rbn' as working -> highest confidence."
  elif [ -n "$ACC_IDLE$ACC_DRAIN" ]; then
    log "  ACC previously found working: idle=[${ACC_IDLE:-none}] drain=[${ACC_DRAIN:-none}]"
    log "  Tester recommends: ${RECO}. If these differ, trust the tester's freshly-verified switch and PIN it."
  else
    log "  (ACC has no working-switches history yet -- the tester result is the primary source.)"
  fi
  if [ -n "$ACC_SW_NOW" ]; then
    asn="${ACC_SW_NOW##*/}"
    if case "|$STUCKS|$REASSERT|" in *"$asn"*) true;; *) false;; esac; then
      log "  ! ACC is CURRENTLY set to '$ACC_SW_NOW', which the tester found LATCHES/flickers."
      log "    -> likely cause of 'charging stops and never resumes' AND the switch 'auto-shifting' to non-working."
      log "    -> FIX: pin the tester's recommended switch (the acc -s charging_switch line above)."
    else
      log "  ACC is currently using: $ACC_SW_NOW"
    fi
  fi
else
  log "  (ACC not installed -- install it and re-run to cross-validate against ACC's own detection history.)"
fi

REKICK=no; REKICK_KIND=; REKICK_NODES=
for _rk in "$PSY/usb/apsd_rerun" "$PSY/battery/apsd_rerun" /sys/class/qcom-battery/apsd_rerun \
           "$BATT/rerun_aicl" "$PSY/usb/rerun_aicl" /sys/class/qcom-battery/rerun_aicl; do
  [ -w "$_rk" ] && { REKICK=yes; REKICK_KIND=qcom-smb5; REKICK_NODES="$REKICK_NODES ${_rk##*/}"; }
done
for _rk in "$PSY/battery/dp_dm" "$PSY/usb/dp_dm"; do [ -w "$_rk" ] && REKICK_NODES="$REKICK_NODES dp_dm"; done
if [ "$REKICK" = no ] && [ -w /proc/mtk_battery_cmd/en_power_path ]; then REKICK=yes; REKICK_KIND=mtk; REKICK_NODES="en_power_path"; fi
if [ "$REKICK" = no ]; then
  case " $DRVS " in
    *glink*|*ucsi*|*business_charger*|*qti_battery_charger*|*mmi*) REKICK=replug-only; REKICK_KIND="glink/ucsi";;
  esac
  [ "$REKICK" = no ] && { for _u in "$PSY"/ucsi-source-psy*; do [ -e "$_u" ] && { REKICK=replug-only; REKICK_KIND=ucsi; break; }; done; }
fi
REKICK_NODES="${REKICK_NODES# }"
case $REKICK in
  yes)         REKICK_MSG="SUPPORTED ($REKICK_KIND: $REKICK_NODES) -- AccA 'Re-kick fast charge on plug' works on this phone";;
  replug-only) REKICK_MSG="NONE in software ($REKICK_KIND charger self-negotiates PD) -- if fast charge drops, physically unplug+replug or reboot; the AccA toggle cannot help here";;
  *)           REKICK_MSG="none found (charger self-manages; the AccA toggle is a harmless no-op here)";;
esac

log ""
log "==== LAYER RECAP ($_scanmode scan -- what ran) ===="
log "  L0-3 setup/baseline      : OK ($([ "$BLINDV" = 1 ] && echo "BLIND verify: status/charge_type/voltage" || echo "current-delta verify"))"
log "  L4/4b known + groups     : tested (hits routed above)"
log "  L5  native level-limits  : $([ -n "$(level_writable)" ] && echo "present / accepts values" || echo "none")"
log "  S2  unplug fingerprint   : ${OBS_UNPLUG:-0} node(s) moved"
log "  L6  discovery            : ${n_disc:-0} charge-control node(s)"
log "  L6b new-line auto-test   : ${tested_new:-0} trusted switch(es) tested; ${obs_n:-0} unrecognized flagged read-only"
log "  write policy             : trusted reversible switches + native %-limits, plus unknown/vendor/learned nodes that pass the safety deny-list (SUPER/6c/6e/6f/6g) -- every write snapshotted and replayed; deny-listed hardware never touched"
log "  L6c firmware-observed    : ${tested_gen:-0} candidate(s) tested"
log "  L6d combo engine         : ${cn:-0} grouped candidate(s)"
log "  L6e firmware-teaching    : teacher=${TEACH_P:-none}; learned $NLEARN, tested $TEACHED, VERIFIED $TBUILT new switch(es)$([ -n "$BUILT" ] && echo " + built 1 combo")"
log "  fast-charge re-kick      : $REKICK_MSG"
log ""
log "=====SUMMARY====="
log "AMPS v$V (Adaptive Multi-device Probe & Selector)"
log "SCAN_MODE=$_scanmode"
log "DATE=$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)"
log "DEVICE=${DB_BRAND}_${DB_DEV}"
log "DEVICE_SPOOFED=$SPOOF"
if [ "$SPOOF" = 1 ]; then
  log "DEVICE_REPORTED=${SW_BRAND}_${SW_DEV} (${SW_MODEL})   <- FAKE, do not file under this"
  log "DEVICE_HW=${HW_BRAND} ${HW_MODEL}${HW_DEV:+ ($HW_DEV)}${DT_MODEL:+  dt='${DT_MODEL}'}${CHG_FAMILY:+  chg=${CHG_FAMILY}}"
fi
log "SOC=$(getprop ro.board.platform 2>/dev/null)"
log "ANDROID=$(getprop ro.build.version.release 2>/dev/null)"
log "ACC=${ACCV:-no}"
log "SENSOR=${CURF:-none}"
log "UNITS=$UNIT SIGN=$CHGDIR CONF=$SIGN_CONF SRC=$POL_SRC MODE_DEP=${SIGN_MODE_DEP:-0} BASE=$RAW"
log "SYSFS_STATUS=$ST ANDROID_STATUS=${AST:-na}"
log "BATT_TEMP=$(batt_temp) (0.1C units)  CAPACITY=${CAP}% (end $(rd $BATT/capacity | sed -n '1p' | pclean)%)"
log "IDLE_MODE=$([ -n "$BYPASS" ] && echo yes || { [ "$SKIPALL" = 1 ] && echo unknown || echo no; })   (bypass / battery-idle charging support)"
log "LINKDROP=${LINKDROP:-}"
log "REKICK=$REKICK${REKICK_KIND:+ ($REKICK_KIND)}${REKICK_NODES:+ [$REKICK_NODES]}"
log "ACTIVE=$ACTIVE SKIPALL=$SKIPALL"
log "CUR_USABLE=$CUR_USABLE CUR_FROZEN=$CUR_FROZEN BLIND=$BLINDV PROOF=$PROOF"
log "VOLT_mV=$(vmv) V0=$V0 VNOISE=$VNOISE VDROP=$VDROP VRISE=$VRISE"
log "DRIVERS=${DRVS# }"
log "OBS_UNPLUG=$OBS_UNPLUG OBS_ENGAGE=$OBS_ENGAGE"
log "BYPASS=${BYPASS#\|}"
log "CUT=${CUT#\|}"
log "DRAIN=${DRAIN#\|}"
log "THROTTLE=${THROTTLE#\|}"
log "NOT_HELD=${NOTHELD#\|}"
log "BYPASS_HELD=${BYPASS_HELD#\|}"
log "REASSERT=${REASSERT#\|}"
log "LEVELOK=${LEVELOK#\|}"
log "NEWHITS=${NEWHITS#\|}"
log "GENHITS=${GENHITS#\|}"
log "SUPERHITS=${SUPERHITS#\|}"
log "LEARNED=${LEARNED#\|}"
log "BUILT=${BUILT#\|}"
log "TEACH=teacher=${TEACH_P:-none} learned=$NLEARN tested=$TEACHED verified=$TBUILT"
log "OBSERVED_ONLY=${obs_n:-0} (switch-like/firmware-moved nodes READ but NOT written)"
log "WARN_DIAG=$(printf '%s' "$WARN" | tr '\n' ' ' | sed 's/^ *//;s/  */ /g')"
log "WRITE_POLICY=trusted-switches+native-limits+denylist-clean-unknowns"
log "RESUME=${RESUMES#\|}"
log "STUCK=${STUCKS#\|}"
log "SUGGEST_SWITCH=${SUGGEST:-none}"
log "FIRST_RESPONDING=${WORKING:-none}"
log "RECOMMENDED=$RECO"
log "PATH_SENSITIVE=$(case "$RECO" in *"native level"*) echo no;; *CUT*|*BYPASS*|*DRAIN*|*drain*|*discharges*) echo yes;; *) echo no;; esac)"
log "=====END====="
log ""
log "CUT means charge stop observed; it does not prove that charger input was cut."
if [ -s "$BK/input-evidence" ]; then
  log "Measured input evidence (paired positive reads; battery hold is graded separately):"
  while IFS= read -r _ie; do log "  $_ie"; done < "$BK/input-evidence"
fi
log "recommended switch: $RECO"
if [ "${MODE:-quick}" = complete ]; then
  log ""
  log "================ ALL WORKING SWITCHES (best first) ================"
  [ -n "${RECO_LBL:-}" ] && log "  * RECOMMENDED   $RECO"
  printf '%s\n' "$BYPASS|$(level_enf)|$CUT|$DRAIN" | tr '|' '\n' | sed '/^$/d' | awk '!s[$0]++' | while read -r _sl; do
    [ -n "$_sl" ] || continue
    case "${RECO_LBL:-}" in *"$_sl"*) continue;; esac
    case "$_sl" in *"${RECO_LBL:-zzz_none}"*) continue;; esac
    _st="$(awk -F'\t' -v l="$_sl" '$1==l{v=$2} END{print v}' "$BK/stab" 2>/dev/null)"
    _sc="$(awk -F'\t' -v l="$_sl" '$4==l{v=$1} END{print v}' "$REG" 2>/dev/null)"
    _sc=${_sc:-unknown}
    case "$_st" in
      daemon-held) log "  ~ daemon-held   $_sl   [$_sc] (re-arms alone, but the daemon holds it flat -- usable)";;
      *)           log "  + also works    $_sl [$_sc]";;
    esac
  done
  if [ -n "$LEAKY$REASSERT$THROTTLE" ]; then
    _wk="$BYPASS|$(level_enf)|$CUT|$DRAIN"
    printf '%s\n' "$LEAKY|$REASSERT|$THROTTLE" | tr '|' '\n' | sed '/^$/d' | awk '!s[$0]++' | while read -r _sl; do
      [ -n "$_sl" ] || continue
      case "|$_wk|" in *"|$_sl|"*) continue;; esac
      log "  ! risky         $_sl"
    done
    log "    (! = re-arms EVEN when re-applied each poll, or only throttles -- can overcharge; pick only if you accept it)"
  fi
  log "  Best bypass first, then cuts.  ~ daemon-held = works but the daemon must keep re-applying it."
  log "==================================================================="
fi
log ""
ART=/data/local/tmp/acc-compat-verified
acls=unknown
case "$RECO" in
  *"native level"*) acls=level;;
  *"discharges while plugged"*|*"CUT/drain"*) acls=drain;;
  *BYPASS*) acls=bypass;;
  *CUT*) acls=cut;;
  *throttle*) acls=throttle;;
esac
case "${RECO_CLS:-}" in
  native-level) acls=level;;
  bypass|cut|drain|throttle) acls="$RECO_CLS";;
esac
_pnote="$(path_note "$acls")"; [ -n "$_pnote" ] && { log ""; log "  NOTE (charge path): $_pnote"; }
case "$RECO" in
  none) aconf=none;; *LATCHES*) aconf=latch-needs-rearm;; *"accepts values"*) aconf=unconfirmed;; *history*|*ACC-confirmed*) aconf=from-ACC-history;; *) aconf=verified;;
esac
[ "${LVL_BY_ACC:-0}" = 1 ] && aconf=from-ACC-history
[ -n "${_FS_UNVERIFIED:-}" ] && [ "$RECO_LBL" = "$_FS_UNVERIFIED" ] && aconf=needs-test
LONG_PICK=0
[ -n "${RECO_LBL:-}" ] && case "|${LONGOK:-}|" in *"|$RECO_LBL|"*) LONG_PICK=1;; esac
aconf="$(pump_conf "$aconf" "$acls" "${DRVS:-}" "$LONG_PICK")"
[ "${BLINDV:-0}" = 1 ] && case "$acls" in bypass|cut|drain) [ "$aconf" = verified ] && aconf=needs-test;; esac
_advc="$(getprop ro.product.device 2>/dev/null)"; [ -n "$_advc" ] || _advc="$(getprop ro.build.product 2>/dev/null)"; [ -n "$_advc" ] || _advc="$(getprop ro.product.name 2>/dev/null)"
_advs="$(getprop ro.board.platform 2>/dev/null)"; [ -n "$_advs" ] || _advs="$(getprop ro.hardware 2>/dev/null)"
RESUME_OK=na
[ -n "${RECO_LBL:-}" ] && case "$RESUMES" in
  *"|$RECO_LBL=after-reset"*)  RESUME_OK=after-reset;;
  *"|$RECO_LBL=after-rekick"*) RESUME_OK=after-rekick;;
  *"|$RECO_LBL=SLOW"*)         RESUME_OK=slow;;
  *"|$RECO_LBL=STUCK"*)        RESUME_OK=stuck;;
  *"|$RECO_LBL=UNKNOWN"*)      RESUME_OK=unknown;;
  *"|$RECO_LBL=OK"*)           RESUME_OK=ok;;
esac
aconf="$(conf_resume "$aconf" "$acls" "$RESUME_OK")"
REARM_DONE=no; printf '%s' "${SUGGEST:-}" | grep -Eq "$REARM_RE" && REARM_DONE=yes
ACCCUR="$(acc_current)"; ALTS="$(emit_alts)"
_recstab="$(awk -F'\t' -v l="${RECO_LBL:-}" '$1==l{v=$2} END{print v}' "$BK/stab" 2>/dev/null)"; [ -n "$_recstab" ] || _recstab=holds-alone
_reclat=no; case "$RECO" in *LATCHES*) _reclat=yes;; esac; case "|${STUCKS:-}|" in *"|${RECO_LBL:-_NONE_}|"*) _reclat=yes;; esac
case "$(artifact_kind "$aconf" "${SUGGEST:-}")" in
  switch)
    { printf 'schema=1\ncharging_switch=%s\nclass=%s\nconf=%s\nrec_stability=%s\nrec_latch=%s\npolarity=%s\nunits=%s\nresume=%s\nweak_charger=%s\nrearm_checked=%s\ndevice=%s\nsoc=%s\nscript=acc-compat\ntester_version=%s\nts=%s\n' "$SUGGEST" "$acls" "$aconf" "$_recstab" "$_reclat" "${POLARITY:-normal}" "${CUR_UNIT:-unknown}" "$RESUME_OK" "${WEAK_CHARGER:-0}" "$REARM_DONE" "$_advc" "$_advs" "$V" "${TS:-}"
      [ -n "$ACCCUR" ] && printf '%s\n' "$ACCCUR"
      [ -n "$ALTS" ] && printf '%s\n' "$ALTS"
      printf 'ok=1\n'; } > "${ART}.tmp" 2>/dev/null ;;
  *)
    _nsr=no-pinnable; [ "$aconf" = none ] && _nsr=none
    { printf 'schema=1\nresult=no-switch\nreason=%s\npolarity=%s\nweak_charger=%s\ndevice=%s\nsoc=%s\nscript=acc-compat\ntester_version=%s\n' "$_nsr" "${POLARITY:-normal}" "${WEAK_CHARGER:-0}" "$_advc" "$_advs" "$V"
      [ -n "$ACCCUR" ] && printf '%s\n' "$ACCCUR"
      printf 'ok=1\n'; } > "${ART}.tmp" 2>/dev/null ;;
esac
# The artifact stays private until restore() verifies the final controls.
ART_READY=1
if [ -s "$SNAP" ]; then
  _spr_restore=${_RESTORING:-0}; _RESTORING=1; icl_repair; _RESTORING=$_spr_restore
fi
# Charger report
_csr(){ cat "$1" 2>/dev/null | sed -n '1p'; }
_csn(){ local c; c="$(rd_ma "$1")" || { echo 0; return 1; }; echo "${c#-}"; }
_cscap(){ _v=$(_csr "$1"); case "$_v" in ''|*[!0-9]*) echo 0;; *) [ "$_v" -ge 100000 ] && echo $((_v/1000)) || echo "$_v";; esac; }
_ct="$(_csr $PSY/battery/charge_type)"; _stt="$(_csr $PSY/battery/status)"
_imax=0; _iin=0; _iinvalid=0; _vbus=0; _src=none
for _u in usb ac main dc wireless pc_port; do
  [ -r "$PSY/$_u/online" ] || continue
  [ "$(_csr "$PSY/$_u/online")" = 1 ] || continue
  _src=$_u; break
done
if [ "$_src" = none ]; then
  for _d in "$PSY"/*; do
    [ -r "$_d/online" ] || continue
    [ "$(_csr "$_d/online")" = 1 ] || continue
    case "$(_csr "$_d/type")" in USB*|Mains|AC|ac|Wireless|wireless|BrickID) _src=${_d##*/}; break;; esac
  done
fi
if [ "$_src" = none ]; then
  for _d in "$PSY"/*; do
    [ -r "$_d/online" ] || continue
    [ "$(_csr "$_d/online")" = 1 ] || continue
    case "$(_csr "$_d/type")" in [Bb]attery|BMS|bms) continue;; esac
    _src=${_d##*/}; break
  done
fi
if [ "$_src" != none ] || [ "$_stt" = Charging ] || [ "$_stt" = Full ]; then
  for _u in "$_src" usb main main-charger mainchg charger gccd pc_port dc wireless; do
    [ "$_u" != none ] && [ -d "$PSY/$_u" ] || continue
    case "$_u" in dc|wireless) [ "$_src" = "$_u" ] || continue;; esac
    [ "$_src" != none ] && [ "$_u" != "$_src" ] && [ -r "$PSY/$_u/online" ] && [ "$(_csr "$PSY/$_u/online")" = 0 ] && continue
    _uc=$(_cscap "$PSY/$_u/current_max")
    [ "${_uc:-0}" -gt "${_imax:-0}" ] 2>/dev/null && _imax=$_uc
    [ "$_vbus" != 0 ] || _vbus=$(voltage_mv "$PSY/$_u/voltage_now")
    if [ "$_iin" = 0 ]; then
      for _cf in "$PSY/$_u/input_current_now" "$PSY/$_u/current_now"; do
        if _cv=$(_csn "$_cf"); then _iin=$_cv; _iinvalid=1; [ "$_iin" = 0 ] || break; fi
      done
    fi
  done
fi
_ptype=
for _tn in real_type usb_type type; do
  [ -n "$_ptype" ] && break
  for _u in "$_src" usb main; do
    [ "$_u" != none ] && [ -f "$PSY/$_u/$_tn" ] || continue
    _ptype="$(_csr "$PSY/$_u/$_tn")"
    case "$_ptype" in
      *'['*']'*) _pt2=${_ptype#*[}; _ptype=${_pt2%%]*} ;;
    esac
    case "$_ptype" in ''|Unknown|unknown|USB|usb|SDP|CDP|USB_SDP|USB_CDP|USB_FLOAT|Battery|BMS) _ptype=;; esac
    [ -n "$_ptype" ] && break
  done
done
_fastport=0
case "$_ptype" in
  *HVDCP*|*hvdcp*|*PD*|*pps*|*PPS*|*QC*|*SCP*|*VOOC*|*WARP*|*DASH*|*DCP*|Mains|AC|ac) _fastport=1;;
esac
_ccc=$(_cscap $PSY/battery/constant_charge_current_max); [ "$_ccc" = 0 ] && _ccc=$(_cscap $PSY/main/constant_charge_current_max)
_ibvalid=1; _ibua=$(rd_current "$CURF") || { _ibvalid=0; _ibua=0; }; _ib=$(( ${_ibua#-} / 1000 )); _vbuv=$(voltage_uv "$BATT/voltage_now"); _vb=$((_vbuv / 1000))
_ibbad=0
[ "${_ccc:-0}" -gt 0 ] 2>/dev/null && [ "${_ib:-0}" -gt "$(( _ccc * 3 / 2 ))" ] 2>/dev/null && _ibbad=1
_iinbad=0; [ "$_iinvalid" = 1 ] && [ "${_vbus:-0}" -gt 0 ] 2>/dev/null && [ "${_ib:-0}" -gt 0 ] 2>/dev/null && [ "${_vb:-0}" -gt 0 ] 2>/dev/null && [ "$(power_mw "$((_vbus * 1000))" "$((_iin * 1000))")" -lt "$(( $(power_mw "$_vbuv" "$_ibua") / 2 ))" ] 2>/dev/null && _iinbad=1
[ "$_ibbad" = 1 ] && _iinbad=0
[ "${_imax:-0}" -gt 0 ] 2>/dev/null && [ "${_iin:-0}" -gt "$(( _imax * 2 ))" ] 2>/dev/null && _iinbad=1
case "${_stt:-}" in
  Charging|charging|Full|full)
    [ "$_ibbad" = 0 ] && [ "${_imax:-0}" -gt 0 ] 2>/dev/null && [ "${_ib:-0}" -gt "$(( _imax * 3 / 2 ))" ] 2>/dev/null && _iinbad=1 ;;
esac
log "+----------------------------------------------------"
log "|  CHARGER / SPEED"
log "|  source=$_src  negotiated=${_ptype:-unknown}  charge_type=${_ct:-?}  status=${_stt:-?}"
_iind="${_iin}mA"
[ "$_iinvalid" = 1 ] && [ "$_iinbad" = 0 ] || _iind="unavailable (unknown or contradictory sensor)"
log "|  input:   Imax=${_imax}mA  Iin=${_iind}  Vbus=${_vbus}mV"
_cccd="${_ccc}mA"; [ "$_ccc" -gt 0 ] 2>/dev/null || _cccd="n/a"
_ibd=
if [ "$_ibbad" = 1 ]; then _ibd=" (stale/implausible sample -- exceeds the charge-IC ceiling)"
else case "${_stt:-}" in Charging|charging|Full|full) :;; *) [ "${_ib:-0}" -gt 0 ] 2>/dev/null && _ibd=" (magnitude only -- status is '${_stt:-?}', so this is current LEAVING the pack)";; esac; fi
if [ "${CUR_UNIT:-unknown}" = unknown ] || [ "${_ibvalid:-1}" != 1 ]; then
  log "|  battery: I=n/a V=${_vb}mV power=n/a   IC cap (CCC)=${_cccd}"
else
  log "|  battery: I=${_ib}mA  V=${_vb}mV  (~$(power_mw "$_vbuv" "$_ibua")mW)${_ibd}   IC cap (CCC)=${_cccd}"
fi
if [ "${CUR_UNIT:-unknown}" = unknown ] || [ "${_ibvalid:-1}" != 1 ]; then
  log "|  -> battery current unit or reading unknown; battery current/power unavailable. No charger-speed diagnosis."
elif [ "$_src" = none ] && [ "$_stt" != Charging ] && [ "$_stt" != Full ]; then
  log "|  -> not plugged"
elif [ -n "${STUCKS:-}" ] && [ "$(chg_now)" != 1 ]; then
  log "|  -> POST-PROBE RECOVERY REQUIRED: charging has not been confirmed after testing. Ignore charger-speed"
  log "|     numbers from this instant; physically unplug + re-plug, then measure again. This is not"
  log "|     evidence of a weak cable or a normal input cap. Latching: ${STUCKS#\|}"
elif [ "${_ibbad:-0}" = 1 ]; then
  log "|  -> BATTERY CURRENT SAMPLE IS STALE: ${_ib}mA exceeds the charge IC's ${_ccc}mA ceiling."
  log "|     Input telemetry is ~${_iin}mA (up to ${_imax}mA); ignore this instant's battery power and"
  log "|     resample before diagnosing charger speed. AMPS will not blame the cable from this sample."
elif [ "$_iinvalid" != 1 ] || [ "$_iinbad" = 1 ]; then
  log "|  -> input current unavailable: sensor units are unknown or input/battery evidence conflicts."
  log "|     Battery magnitude ~${_ib}mA; this sample cannot diagnose input collapse or a cable limit."
elif [ "$_imax" = 0 ] && [ "$_iin" = 0 ]; then
  _sd="$_src"; [ "$_sd" != none ] || _sd="an unnamed path"
  log "|  -> charging via $_sd, but this kernel publishes no input telemetry on any supply. Speed is"
  log "|     judged from the battery side (~$(power_mw "$_vbuv" "$_ibua")mW). This is a reporting gap, NOT a fault"
  log "|     and NOT an ACC limit."
elif [ "$_fastport" = 1 ] && [ "$_imax" -gt 0 ] 2>/dev/null && [ "$_imax" -le 510 ] 2>/dev/null && [ "${_iinbad:-0}" = 0 ]; then
  _cvn=
  case "$_ptype" in *HVDCP*)
    [ "${_vbus:-0}" -gt 0 ] 2>/dev/null && [ "${_vbus:-0}" -lt 6000 ] 2>/dev/null \
      && _cvn=" The bus has fallen back to ${_vbus}mV; HVDCP normally runs above 5V, so the contract itself has dropped.";;
  esac
  log "|  -> CONTRACT COLLAPSED or THROTTLED: the port negotiated $_ptype but is delivering only ~${_imax}mA.${_cvn}"
  log "|     This is NOT a weak cable and NOT an ACC limit. A physical UNPLUG + RE-PLUG normally"
  log "|     restores it. A hot battery or a high charge level also throttles legitimately -- check"
  log "|     the temperature above before chasing it."
elif [ "$_imax" -gt 0 ] 2>/dev/null && [ "$_imax" -le 510 ] 2>/dev/null && [ "${_iinbad:-0}" = 0 ]; then
  _cccm="the IC can pull ${_ccc}mA"
  [ "$_ccc" -gt 0 ] 2>/dev/null || _cccm="this kernel does not publish the IC's own current cap"
  log "|  -> INPUT-CAPPED ~${_imax}mA = USB SDP (PC port / data tether / weak cable). NOT a phone/ACC limit;"
  log "|     ${_cccm}. Use a wall charger + good cable. If it stays low there, the kernel"
  log "|     is not negotiating fast-charge (APSD) -- the real 'custom ROM charges slower' cause."
elif [ "$_ccc" -gt 0 ] 2>/dev/null && [ "$_imax" -gt 0 ] 2>/dev/null && [ "$_ccc" -lt "$_imax" ] 2>/dev/null; then
  log "|  -> IC/THERMAL-CAPPED: CCC ${_ccc}mA < input ${_imax}mA. The charge IC or thermal mitigation is the ceiling, not the charger."
elif [ "${_iinbad:-0}" = 1 ]; then
  log "|  -> battery drawing ~${_ib}mA (~$(power_mw "$_vbuv" "$_ibua")mW); input negotiated up to ${_imax}mA. (Iin=${_iin}mA is a stale/low sample -- input and battery nodes were not sampled at the same instant; trust the battery-side power.)"
else
  log "|  -> input ~${_iin}mA (up to ${_imax}mA) / battery ~${_ib}mA -- source+IC are delivering; compare against the stock-ROM number for the fast-charge target."
fi
restore
log "+===================================================="
log "|  VERDICT  (AMPS v$V${_AMPSID:+ [$_AMPSID]})"
log "|  Device:       $(getprop ro.product.model 2>/dev/null) [$_advc / $_advs]"
log "|  Best switch:  ${SUGGEST:-none}"
log "|  Type: $acls    Confidence: $aconf"
log "|  Restoration unresolved: ${fail:-0} (before policy handoff)"
[ "${FS_DEMOTED:-0}" = 1 ] && log "|  note: the stress test DEMOTED an earlier pick -- any 'working'/'YES' line higher in this report naming a DIFFERENT switch is overridden by THIS box."
if [ -n "$SUGGEST" ]; then
  log "|"
  case "$aconf" in
    verified) log "|  ==> USE THIS SWITCH:  $SUGGEST";;
    *)        log "|  ==> BEST CANDIDATE (see Confidence above):  $SUGGEST";;
  esac
  log "|      acc -s charging_switch='$SUGGEST'"
fi
case "$aconf" in
  verified) log "|  -> In AccA: tap 'Apply & Lock' -- pins this proven switch directly (no re-test, no 'connect charger')";;
  pump-needs-long-test) log "|  -> Charge-pump device: held 15s but may leak under load -- AccA live-tests; watch for slow drain at the cap";;
  latch-needs-rearm) log "|  -> This switch LATCHES -- AccA will not auto-pin; needs reboot/re-arm";;
  none) log "|  -> No safe switch found this run -- AccA makes no change";;
  *) log "|  -> Unconfirmed -- re-run plugged at 40-80% to verify before pinning";;
esac
if [ "${WANT_UNPLUG:-0}" != 1 ]; then case "$aconf" in
  verified) :;;
  *) log "|"
     log "|  TIP: didn't nail it? For the deepest scan, run Deep with 'Highest accuracy' --"
     log "|       it will ASK YOU TO UNPLUG the charger, which reveals hidden vendor switches"
     log "|       the firmware only writes when power leaves (works even with no current sensor).";;
esac; fi
log "+===================================================="
log ""
log "=================================================="
log "  YOUR REPORT IS SAVED HERE (open your Files app):"
log "    $(friendly "$OUTDIR") > $OUTBASE"
log "    full path: $(canon "$OUT")"
log "    (each run makes a NEW dated file -- nothing is overwritten)"
[ "$OUT" = "$OUT2" ] || log "    backup copy: $OUT2"
log "    don't see it? open Files > Internal storage > Download and pull down to refresh."
log ""
log "  EASIEST OF ALL: just COPY ALL THIS TEXT from the"
log "  terminal and paste it back to us -- no file needed."
log "=================================================="
log "(restoring now -- wait for 'restored' below, then you're done)"
exit 0
