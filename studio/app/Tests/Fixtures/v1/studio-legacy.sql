-- Studio 8f5df7d base schema, before opening the first connection.
CREATE TABLE IF NOT EXISTS projects(
  slug TEXT PRIMARY KEY, name TEXT, repo TEXT, kind TEXT, platforms TEXT, bundle_id TEXT, state TEXT DEFAULT 'active',
  workdir TEXT, workspace TEXT, chats TEXT DEFAULT '{}', policy TEXT DEFAULT '{}', created REAL, updated REAL, served REAL DEFAULT 0);
CREATE TABLE IF NOT EXISTS work(
  id INTEGER PRIMARY KEY AUTOINCREMENT, project TEXT, kind TEXT, title TEXT, payload TEXT DEFAULT '{}', state TEXT DEFAULT 'queued',
  priority INTEGER DEFAULT 0, stage TEXT DEFAULT '', last_result TEXT DEFAULT '', next_action TEXT DEFAULT '', blocker TEXT DEFAULT '',
  attempts INTEGER DEFAULT 0, not_before REAL DEFAULT 0, created REAL, updated REAL);
CREATE TABLE IF NOT EXISTS steps(
  id INTEGER PRIMARY KEY AUTOINCREMENT, work_id INTEGER, project TEXT, node TEXT, role TEXT, provider TEXT, model TEXT, session_id TEXT,
  state TEXT, started REAL, ended REAL, tokens TEXT DEFAULT '{}', cost_usd REAL, summary TEXT DEFAULT '', key TEXT, result TEXT);
CREATE TABLE IF NOT EXISTS routing(
  id INTEGER PRIMARY KEY AUTOINCREMENT, ts REAL, work_id INTEGER, project TEXT, node TEXT, inputs TEXT, specialist TEXT, provider TEXT,
  model TEXT, reason TEXT, scores TEXT, second_of INTEGER, outcome TEXT DEFAULT 'pending', outcome_detail TEXT DEFAULT '');
CREATE TABLE IF NOT EXISTS evidence(
  id INTEGER PRIMARY KEY AUTOINCREMENT, ts REAL, project TEXT, work_id INTEGER, kind TEXT, check_name TEXT, target TEXT, sdk TEXT, os TEXT,
  device TEXT, result TEXT, summary TEXT, log_path TEXT, commit_sha TEXT, detail TEXT DEFAULT '{}');
CREATE TABLE IF NOT EXISTS approvals(
  id TEXT PRIMARY KEY, project TEXT, work_id INTEGER, action TEXT, scope TEXT, digest TEXT, code_hash TEXT, state TEXT DEFAULT 'pending',
  urgency TEXT DEFAULT 'normal', summary TEXT, evidence TEXT, recommended TEXT, defer_consequence TEXT, requested REAL, expires REAL,
  decided REAL, decided_by TEXT, decision_channel TEXT, default_action TEXT DEFAULT '');
CREATE TABLE IF NOT EXISTS notifications(
  id INTEGER PRIMARY KEY AUTOINCREMENT, ts REAL, channel TEXT, urgency TEXT, project TEXT, subject TEXT, body TEXT, approval_id TEXT,
  state TEXT DEFAULT 'queued', sent REAL, ref TEXT DEFAULT '');
CREATE TABLE IF NOT EXISTS audit(
  seq INTEGER PRIMARY KEY AUTOINCREMENT, ts REAL, actor TEXT, event TEXT, project TEXT, work_id INTEGER, ref TEXT, data TEXT,
  prev_hash TEXT, hash TEXT);
CREATE TABLE IF NOT EXISTS leases(resource TEXT PRIMARY KEY, holder TEXT, acquired REAL, expires REAL);
CREATE TABLE IF NOT EXISTS quota(
  id INTEGER PRIMARY KEY AUTOINCREMENT, ts REAL, pool TEXT, win TEXT, used_pct REAL, resets_at REAL, label TEXT, source TEXT, plan TEXT,
  detail TEXT DEFAULT '{}');
CREATE TABLE IF NOT EXISTS external_actions(
  key TEXT PRIMARY KEY, project TEXT, action TEXT, state TEXT, attempts INTEGER DEFAULT 0, request TEXT, response TEXT DEFAULT '{}',
  created REAL, updated REAL);
CREATE TABLE IF NOT EXISTS decisions(
  id INTEGER PRIMARY KEY AUTOINCREMENT, ts REAL, project TEXT, work_id INTEGER, kind TEXT, title TEXT, status TEXT, path TEXT,
  commit_sha TEXT, data TEXT);
CREATE TABLE IF NOT EXISTS failures(
  id INTEGER PRIMARY KEY AUTOINCREMENT, ts REAL, project TEXT, work_id INTEGER, check_name TEXT, symptoms TEXT, attempts TEXT DEFAULT '[]',
  verification TEXT DEFAULT '', next_action TEXT DEFAULT '', state TEXT DEFAULT 'open');
CREATE TABLE IF NOT EXISTS kv(key TEXT PRIMARY KEY, value TEXT);
CREATE TABLE IF NOT EXISTS rag_docs(
  id INTEGER PRIMARY KEY AUTOINCREMENT, scope TEXT, source TEXT, kind TEXT, title TEXT, revision TEXT, sdk TEXT, retrieved REAL,
  expires REAL, sha TEXT, stale INTEGER DEFAULT 0, UNIQUE(scope, source));
CREATE VIRTUAL TABLE IF NOT EXISTS rag_fts USING fts5(text, scope UNINDEXED, kind UNINDEXED, doc_id UNINDEXED, ord UNINDEXED,
  tokenize='porter unicode61');
CREATE TABLE IF NOT EXISTS wf(work_id INTEGER PRIMARY KEY, next TEXT, state TEXT, updated REAL);
CREATE INDEX IF NOT EXISTS work_state ON work(state, not_before);
CREATE INDEX IF NOT EXISTS quota_pool ON quota(pool, win, ts);
INSERT INTO steps(id, summary) VALUES(42, 'legacy step');
