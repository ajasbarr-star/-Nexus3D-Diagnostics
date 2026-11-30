/**
 * Parses an event timestamp while allowing delayed offline uploads.
 * Historical timestamps are intentionally not age-limited; only timestamps
 * implausibly far in the future are rejected.
 */
export function parseDiagnosticEventTimestamp(
  value: unknown,
  now: Date = new Date(),
  futureToleranceMs = 5 * 60 * 1000,
): Date | null {
  if (!Number.isFinite(futureToleranceMs) || futureToleranceMs < 0) return null;
  let parsed: Date;
  if (typeof value === "string") {
    if (!value.trim()) return null;
    parsed = new Date(value);
  } else if (typeof value === "number" && Number.isFinite(value)) {
    parsed = new Date(value);
  } else {
    return null;
  }
  const timestamp = parsed.getTime();
  if (!Number.isFinite(timestamp) || timestamp > now.getTime() + futureToleranceMs) return null;
  return parsed;
}
