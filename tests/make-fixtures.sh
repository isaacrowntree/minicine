#!/usr/bin/env bash
# Generates tiny (31 s, 64x36) test videos whose audio/subtitle layouts copy common release patterns.
# The names are invented; only the track layouts matter. Usage: tests/make-fixtures.sh [out-dir]
set -euo pipefail
OUT=${1:-"$(cd "$(dirname "$0")" && pwd)/.fixtures"}
rm -rf "$OUT"; mkdir -p "$OUT"
SRT=$(mktemp -d); trap 'rm -rf "$SRT"' EXIT
# Styled like a real release (ffmpeg keeps <font> tags): Play on TV must send plain text.
printf '1\n00:00:00,000 --> 00:00:30,000\n<font face="Roboto Medium">subtitle</font>\n' > "$SRT/s.srt"

# make <file> <audio-specs> <sub-specs>
#   audio spec: lang[:title][:default]   sub spec: lang[:title][:default][:forced]   ("und" = unlabelled, "-" = none)
make() {
  local file=$1 audios=$2 subs=$3 ext=${1##*.}
  local args=(-v error -y -f lavfi -i "color=c=gray:s=64x36:r=10:d=31")
  local maps=(-map 0:v) meta=() i=0 n=1
  IFS=',' read -ra A <<< "$audios"
  for a in "${A[@]}"; do args+=(-f lavfi -i "anullsrc=r=8000:cl=mono"); maps+=(-map "$n:a"); n=$((n+1)); done
  local subs_list=()
  [[ $subs != "-" ]] && IFS=',' read -ra subs_list <<< "$subs"
  for s in "${subs_list[@]}"; do args+=(-i "$SRT/s.srt"); maps+=(-map "$n:s"); n=$((n+1)); done
  i=0; for a in "${A[@]}"; do
    IFS=':' read -ra p <<< "$a"
    [[ ${p[0]} != und ]] && meta+=(-metadata:s:a:$i "language=${p[0]}")
    [[ -n ${p[1]:-} ]] && meta+=(-metadata:s:a:$i "title=${p[1]}")
    [[ ${p[2]:-} == default || $i -eq 0 && ${p[2]:-} != nodefault ]] && meta+=(-disposition:a:$i default) || meta+=(-disposition:a:$i 0)
    i=$((i+1)); done
  i=0; for s in "${subs_list[@]}"; do
    IFS=':' read -ra p <<< "$s"
    [[ ${p[0]} != und ]] && meta+=(-metadata:s:s:$i "language=${p[0]}")
    [[ -n ${p[1]:-} ]] && meta+=(-metadata:s:s:$i "title=${p[1]}")
    local d=0
    [[ ${p[2]:-} == default ]] && d=default
    [[ ${p[3]:-} == forced ]] && d=$([[ $d == default ]] && echo default+forced || echo forced)
    meta+=(-disposition:s:$i "$d"); i=$((i+1)); done
  local sc=srt; [[ $ext == mp4 ]] && sc=mov_text
  ffmpeg "${args[@]}" "${maps[@]}" -c:v libx264 -preset ultrafast -c:a aac -b:a 8k -c:s $sc "${meta[@]}" -t 31 "$OUT/$file"
}

# Anime, dub is the default with a "Forced" signs track (common on newer streaming rips) -> Japanese + full English
make "[GroupA] Dub Default Show - 01.mkv"        "eng:::default,jpn"                    "eng:Forced:default:forced,eng,eng:CC"
# Anime, "Signs" default, "Dialogue" second                                              -> Japanese + Dialogue
# Episode 2 of the same show: the player test checks the next episode starts by itself.
make "[GroupA] Dub Default Show - 02.mkv"        "eng:::default,jpn"                    "eng:Forced:default:forced,eng,eng:CC"
make "[GroupA] Signs First Show - 01.mkv"        "eng:::default,jpn"                    "eng:Signs:default,eng:Dialogue"
# Dual audio with release-group track titles                                             -> JAP track + English (GJM)
make "[GroupB] Dual Opus Show - S01E01.mkv"      "jpn:[GroupB] JAP Stereo,eng:[GroupB] ENG Stereo" "eng:English (GJM),fre,ger"
# Japanese only, many subtitle languages                                                 -> Japanese + English
make "[GroupC] Multi Sub Show - 01 [1080p].mkv"  "jpn:AMZN:default"                     "eng:AMZN:default,por,spa,jpn"
# Japanese audio, no English subtitles                                                   -> Japanese, no subs
make "[GroupD] No English Subs - 01.mkv"         "jpn"                                  "fre,ger"
# Two unlabelled audio tracks                                                            -> unsure
make "[GroupE] Unlabelled Audio - 01.mkv"        "und,und"                              "eng"
# Foreign film, unlabelled audio, default subs in another language                       -> full English subs
make "Foreign Default Subs (2025) 1080p.mkv"     "und"                                  "hin:[SDH]:default,eng"
# Korean film in MP4                                                                     -> English subs
make "Korean Film (2024) 2160p.mp4"              "kor"                                  "eng::default,kor"
# Unlabelled audio, several English subtitle kinds                                       -> "Full Dialogue"
make "Many English Subs (2025) 2160p.mkv"        "und"                                  "eng::default,eng:Full Dialogue:default,eng:SDH"
# English film                                                                           -> file defaults
make "English Film (1994) 1080p.mkv"             "eng"                                  "eng:English (SRT),eng:SDH"
echo "$OUT"
