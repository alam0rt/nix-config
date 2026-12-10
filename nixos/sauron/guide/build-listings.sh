# Builds listings.json for guide.iced.cool: Sonarr's and Radarr's calendars
# for yesterday through four weeks out, flagged with what was asked for in
# Seerr. Run by program-guide.service (see ./default.nix), which supplies:
#   $CREDENTIALS_DIRECTORY/{sonarr-api-key,radarr-api-key,seerr-settings}
#   SONARR_URL RADARR_URL SEERR_URL OUT
#
# The page is public, so only what it shows leaves here: no paths, quality
# profiles, file details or who requested what.

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

start=$(date -u -d '-1 day' +%F)
end=$(date -u -d '+28 days' +%F)

get() { # get <url> <api key> <out file>
  curl -fsS --max-time 60 -H "X-Api-Key: $2" -o "$3" "$1"
}

get "$SONARR_URL/api/v3/calendar?start=$start&end=$end&includeSeries=true&unmonitored=false" \
  "$(<"$CREDENTIALS_DIRECTORY/sonarr-api-key")" "$work/sonarr.json"
get "$RADARR_URL/api/v3/calendar?start=$start&end=$end&unmonitored=false" \
  "$(<"$CREDENTIALS_DIRECTORY/radarr-api-key")" "$work/radarr.json"

# Seerr only adds the "by request" badge, so a broken Seerr is not fatal.
seerr_key=$(jq -r '.main.apiKey // empty' "$CREDENTIALS_DIRECTORY/seerr-settings")
if ! get "$SEERR_URL/api/v1/request?take=1000&filter=all" "$seerr_key" "$work/seerr.json"; then
  echo "seerr unreachable; listing without request badges" >&2
  echo '{"results":[]}' >"$work/seerr.json"
fi

jq -n \
  --slurpfile sonarr "$work/sonarr.json" \
  --slurpfile radarr "$work/radarr.json" \
  --slurpfile seerr "$work/seerr.json" \
  --arg start "$start" --arg end "$end" '
  def poster: [(.images // [])[] | select(.coverType == "poster") | .remoteUrl // empty][0];
  def blurb: (.overview // "") | if length > 280 then .[:277] + "..." else . end;

  # Requests that were not declined (status 3).
  ([$seerr[0].results[]? | select(.status != 3) | .media]) as $req
  | ([$req[] | select(.mediaType == "tv" and .tvdbId != null) | {key: (.tvdbId | tostring), value: true}] | from_entries) as $tv
  | ([$req[] | select(.mediaType == "movie" and .tmdbId != null) | {key: (.tmdbId | tostring), value: true}] | from_entries) as $mv

  | {
      generated: (now | todate),
      episodes: [
        $sonarr[0][] | select(.airDateUtc != null) | .series as $s | {
          at: .airDateUtc,
          show: $s.title,
          network: ($s.network // ""),
          season: .seasonNumber,
          episode: .episodeNumber,
          title: (.title // "TBA"),
          runtime: (.runtime // $s.runtime // 0),
          finale: (.finaleType // null),
          ready: (.hasFile // false),
          requested: ($tv[$s.tvdbId | tostring] // false),
          cert: ($s.certification // null),
          genres: (($s.genres // [])[:3]),
          poster: ($s | poster),
          blurb: ($s | blurb)
        }
      ],
      movies: [
        $radarr[0][] | . as $m
        | ({kind: "cinema", d: .inCinemas}, {kind: "digital", d: .digitalRelease}, {kind: "physical", d: .physicalRelease})
        | select(.d != null and .d[:10] >= $start and .d[:10] <= $end)
        # A disc date only matters when it is the way the film will arrive.
        | select(.kind != "physical" or ($m.digitalRelease == null and ($m.hasFile | not)))
        | {
            date: .d[:10],
            kind,
            title: $m.title,
            year: $m.year,
            studio: ($m.studio // ""),
            runtime: ($m.runtime // 0),
            ready: ($m.hasFile // false),
            requested: ($mv[$m.tmdbId | tostring] // false),
            cert: ($m.certification // null),
            genres: (($m.genres // [])[:3]),
            poster: ($m | poster),
            blurb: ($m | blurb)
          }
      ]
    }
' >"$work/listings.json"

install -m 0644 "$work/listings.json" "$OUT.tmp"
mv -f "$OUT.tmp" "$OUT"
echo "listings: $(jq '.episodes | length' "$OUT") episodes, $(jq '.movies | length' "$OUT") movie dates"
