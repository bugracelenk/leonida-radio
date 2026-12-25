// How often Spotify is asked for its state. Pure: no clock and no page here.
//
// limit is the last limit Spotify reported, or null: { kind: "rate" | "quota", until, seen }, both in epoch ms. `until`
// is Spotify's own (the bridge sends it); `seen` is added by the screen: when that limit was first reported to it.
export const LIMIT_AFTER = 600_000;

/** Milliseconds between two reads, or null for none. A control still reads afresh, whatever this says. */
export function spotifyEvery({ playing, macReports, limit, now }) {
  if (limit?.kind === 'quota' && now < limit.seen + LIMIT_AFTER) return null;
  if (limit?.kind === 'rate' && now < limit.until) return null;
  if (!playing || macReports) return 10000;
  return limit?.kind === 'rate' && now < limit.until + LIMIT_AFTER ? 5000 : 2000;
}
