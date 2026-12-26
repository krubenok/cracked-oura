type Reply = (data: unknown, status?: number) => Response;

export function validDay(value: string): boolean {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(value)) return false;
  const date = new Date(value + 'T00:00:00Z');
  return Number.isFinite(date.getTime()) && date.toISOString().slice(0, 10) === value;
}

// The existing journal is account-wide, just like the MCP tag tools.
// Never accept an arbitrary "source" from the client.
export async function journal(req: Request, db: D1Database, path: string, json: Reply) {
  const match = /^\/api\/tags(?:\/([1-9]\d*))?$/.exec(path);
  if (!match) return json({ok: false, error: 'Invalid tag path'}, 400);
  const id = match[1] ? Number(match[1]) : null;
  if (id !== null && !Number.isSafeInteger(id)) return json({ok: false, error: 'Invalid ID'}, 400);
  if (id !== null && req.method === 'DELETE') {
    const result = await db.prepare('DELETE FROM user_tags WHERE id = ?').bind(id).run();
    return json({ok: true, deleted: result.meta.changes});
  }
  if (req.method !== (id === null ? 'POST' : 'PUT')) {
    return json({ok: false, error: 'Method not allowed'}, 405);
  }
  const input = await req.json<Record<string, unknown>>().catch(() => null);
  if (!input || typeof input.label !== 'string' || typeof input.dayKey !== 'string' ||
      typeof input.category !== 'string' || (input.notes != null && typeof input.notes !== 'string') ||
      typeof input.eventTimeMs !== 'number' || !Number.isSafeInteger(input.eventTimeMs) ||
      typeof input.tzOffsetMin !== 'number' || !Number.isInteger(input.tzOffsetMin) || Math.abs(input.tzOffsetMin) > 840) {
    return json({ok: false, error: 'Invalid tag'}, 400);
  }
  const label = input.label.trim();
  const category = input.category.trim().toLowerCase();
  const notes = input.notes?.trim() || null;
  const midnight = Date.parse(input.dayKey + 'T00:00:00Z');
  const local = input.eventTimeMs - 60000 * input.tzOffsetMin;
  if (!validDay(input.dayKey) || local < midnight || local >= midnight + 86400000 ||
      !label || label.length > 80 || !category || category.length > 40 || (notes?.length ?? 0) > 2000 ||
      /[\u0000-\u001f]/.test(label + category) || notes?.includes('\u0000')) {
    return json({ok: false, error: 'Invalid label, time or notes'}, 400);
  }
  const {dayKey, eventTimeMs} = input;
  if (id !== null) {
    const row = await db.prepare(
      'UPDATE user_tags SET event_time_ms = ?, label = ?, category = ?, notes = ? WHERE id = ? AND day_key = ? RETURNING id'
    ).bind(eventTimeMs, label, category, notes, id, dayKey).first<{id: number}>();
    return row ? json({ok: true, id}) : json({ok: false, error: 'Tag not found'}, 404);
  }
  if (typeof input.requestId !== 'string' ||
      !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(input.requestId)) {
    return json({ok: false, error: 'Missing request identifier'}, 400);
  }
  const source = 'ios:' + input.requestId.toLowerCase();
  // A single SQLite write statement serializes concurrent retries. A retry
  // after a lost response must also leave a subsequent edit intact.
  const saved = await db.prepare(
    'INSERT INTO user_tags (day_key, event_time_ms, label, category, notes, source, created_at) ' +
    'SELECT ?, ?, ?, ?, ?, ?, ? WHERE NOT EXISTS ' +
    '(SELECT 1 FROM user_tags WHERE day_key = ? AND source = ?) RETURNING id'
  ).bind(dayKey, eventTimeMs, label, category, notes, source, Date.now(), dayKey, source).first<{id: number}>();
  if (saved) return json({ok: true, id: saved.id});
  const existing = await db.prepare('SELECT id FROM user_tags WHERE day_key = ? AND source = ?')
    .bind(dayKey, source).first<{id: number}>();
  return existing ? json({ok: true, id: existing.id}) : json({ok: false, error: 'Tag changed'}, 409);
}
