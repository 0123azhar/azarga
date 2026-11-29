// Game Studio MCP: this VS Code window's language features as an MCP server (JSON-RPC, one message per line) on a private Unix
// socket ~/.game-studio/vscode/<pid>.sock (dir 700). <pid>.json lists the socket and workspace folders so the studio picks the
// window holding an app, with the extension version so the studio can tell which windows need a reload after an update.
// Read-only except open_file (shows a file) and reload_window (owner only). Every path must be inside a workspace folder.
const vscode = require('vscode'), net = require('net'), fs = require('fs'), path = require('path'), os = require('os');

const VERSION = require('./package.json').version;
const dir = path.join(process.env.GAME_STUDIO_HOME || path.join(os.homedir(), '.game-studio'), 'vscode');
const sock = path.join(dir, `${process.pid}.sock`), info = path.join(dir, `${process.pid}.json`);
let server;
const started = Date.now() / 1000;

const pos = { path: { type: 'string', description: 'file path (absolute, or relative to the first workspace folder)' },
  line: { type: 'integer', description: '1-based line' }, character: { type: 'integer', description: '1-based column' } };
const obj = (props, required = []) => ({ type: 'object', properties: props, required });
const TOOLS = [
  ['get_diagnostics', 'Errors and warnings from VS Code language servers, for one file or the whole workspace.', obj({ path: pos.path, severity: { type: 'string', enum: ['error', 'warning', 'all'] } })],
  ['document_symbols', 'Outline of a file: classes, functions, properties with line numbers.', obj({ path: pos.path }, ['path'])],
  ['workspace_symbols', 'Find symbols by name across the workspace.', obj({ query: { type: 'string' } }, ['query'])],
  ['find_definition', 'Where the symbol at a position is defined.', obj(pos, ['path', 'line', 'character'])],
  ['find_references', 'Every reference to the symbol at a position.', obj(pos, ['path', 'line', 'character'])],
  ['hover', 'Type and documentation of the symbol at a position.', obj(pos, ['path', 'line', 'character'])],
  ['open_editors', 'Files open in this VS Code window, the active one first, with unsaved state.', obj({})],
  ['open_file', 'Show a file in VS Code, optionally at a line.', obj({ path: pos.path, line: pos.line }, ['path'])],
  ['reload_window', 'Reload this VS Code window so an updated extension takes effect (owner only; restarts its terminals and chats).', obj({})],
].map(([name, description, inputSchema]) => ({ name, description, inputSchema }));

const folders = () => (vscode.workspace.workspaceFolders || []).map(f => f.uri.fsPath);
function inside(p) {
  if (!p) throw new Error('path is required');
  const roots = folders(), full = path.resolve(roots[0] || '/', p);
  if (!roots.some(r => full === r || full.startsWith(r + path.sep))) throw new Error('path must be inside a workspace folder');
  return vscode.Uri.file(full);
}
const rel = u => { const f = u.fsPath, r = folders().find(r => f.startsWith(r + path.sep)); return r ? path.relative(r, f) : f; };
const where = l => `${rel(l.uri || l.targetUri)}:${(l.range || l.targetSelectionRange || l.targetRange).start.line + 1}`;
const at = a => new vscode.Position(Math.max(0, (a.line || 1) - 1), Math.max(0, (a.character || 1) - 1));
const cap = (lines, n = 200) => (lines.length > n ? lines.slice(0, n).concat(`… ${lines.length - n} more`) : lines).join('\n') || '(none)';
const SEV = ['error', 'warning', 'info', 'hint'];

async function run(name, a) {
  const exec = (cmd, ...x) => vscode.commands.executeCommand(cmd, ...x);
  switch (name) {
    case 'get_diagnostics': {
      const want = a.severity === 'all' ? 3 : a.severity === 'warning' ? 1 : a.severity === 'error' ? 0 : 1;
      const list = a.path ? [[inside(a.path), vscode.languages.getDiagnostics(inside(a.path))]] : vscode.languages.getDiagnostics();
      const out = [];
      for (const [u, ds] of list) {
        if (!a.path && !folders().some(r => u.fsPath.startsWith(r + path.sep))) continue;
        for (const d of ds) if (d.severity <= want) out.push(`${rel(u)}:${d.range.start.line + 1}:${d.range.start.character + 1} ${SEV[d.severity]} ${d.message}${d.source ? ` [${d.source}]` : ''}`);
      }
      return cap(out);
    }
    case 'document_symbols': {
      const out = [], walk = (ss, ind) => ss.forEach(s => { out.push(`${ind}${vscode.SymbolKind[s.kind]} ${s.name} :${(s.range || s.location.range).start.line + 1}`); if (s.children) walk(s.children, ind + '  '); });
      walk((await exec('vscode.executeDocumentSymbolProvider', inside(a.path))) || [], '');
      return cap(out, 400);
    }
    case 'workspace_symbols':
      return cap(((await exec('vscode.executeWorkspaceSymbolProvider', String(a.query || ''))) || [])
        .filter(s => folders().some(r => s.location.uri.fsPath.startsWith(r + path.sep)))
        .map(s => `${vscode.SymbolKind[s.kind]} ${s.containerName ? s.containerName + '.' : ''}${s.name} ${where(s.location)}`), 100);
    case 'find_definition':
      return cap(((await exec('vscode.executeDefinitionProvider', inside(a.path), at(a))) || []).map(where));
    case 'find_references':
      return cap(((await exec('vscode.executeReferenceProvider', inside(a.path), at(a))) || []).map(where));
    case 'hover':
      return cap(((await exec('vscode.executeHoverProvider', inside(a.path), at(a))) || [])
        .flatMap(h => h.contents.map(c => typeof c === 'string' ? c : c.value)), 60);
    case 'open_editors': {
      const active = vscode.window.activeTextEditor?.document.uri.toString();
      const tabs = vscode.window.tabGroups.all.flatMap(g => g.tabs).filter(t => t.input && t.input.uri);
      tabs.sort((x, y) => (y.input.uri.toString() === active) - (x.input.uri.toString() === active));
      return cap(tabs.map(t => `${rel(t.input.uri)}${t.isDirty ? ' (unsaved)' : ''}${t.input.uri.toString() === active ? ' (active)' : ''}`));
    }
    case 'open_file': {
      const doc = await vscode.workspace.openTextDocument(inside(a.path));
      const r = new vscode.Range(at(a), at(a));
      await vscode.window.showTextDocument(doc, { selection: r, preview: false });
      return `opened ${rel(doc.uri)}${a.line ? ':' + a.line : ''}`;
    }
    case 'reload_window':
      setTimeout(() => exec('workbench.action.reloadWindow'), 300);     // after the reply is written
      return 'reloading';
  }
  throw new Error(`unknown tool ${name}`);
}

async function handle(m) {
  const ok = result => ({ jsonrpc: '2.0', id: m.id, result });
  if (m.method === 'initialize') return ok({ protocolVersion: m.params?.protocolVersion || '2025-06-18', capabilities: { tools: {} }, serverInfo: { name: 'vscode', version: VERSION } });
  if (m.method === 'ping') return ok({});
  if (m.method === 'tools/list') return ok({ tools: TOOLS });
  if (m.method === 'tools/call') {
    try { return ok({ content: [{ type: 'text', text: await run(m.params.name, m.params.arguments || {}) }] }); }
    catch (e) { return ok({ content: [{ type: 'text', text: String(e.message || e) }], isError: true }); }
  }
  return m.id === undefined ? null : { jsonrpc: '2.0', id: m.id, error: { code: -32601, message: `unknown method ${m.method}` } };
}

function writeInfo() {
  fs.writeFileSync(info, JSON.stringify({ pid: process.pid, socket: sock, folders: folders(), version: VERSION, started, updated: Date.now() / 1000 }), { mode: 0o600 });
}

function activate(ctx) {
  fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
  fs.chmodSync(dir, 0o700);
  try { fs.unlinkSync(sock); } catch {}
  server = net.createServer(c => {
    let buf = '';
    c.setEncoding('utf8');
    c.on('data', async d => {
      buf += d;
      let i;
      while ((i = buf.indexOf('\n')) >= 0) {
        const line = buf.slice(0, i); buf = buf.slice(i + 1);
        let m; try { m = JSON.parse(line); } catch { continue; }
        const r = await handle(m);
        if (r && !c.destroyed) c.write(JSON.stringify(r) + '\n');
      }
    });
    c.on('error', () => {});
  });
  server.listen(sock, () => { fs.chmodSync(sock, 0o600); writeInfo(); });
  ctx.subscriptions.push(vscode.workspace.onDidChangeWorkspaceFolders(writeInfo));
  // VS Code's own chat (Copilot agent mode) gets the same tools through `nc -U <socket>`.
  if (vscode.lm?.registerMcpServerDefinitionProvider) {
    ctx.subscriptions.push(vscode.lm.registerMcpServerDefinitionProvider('game-studio.vscode', {
      provideMcpServerDefinitions: () => [new vscode.McpStdioServerDefinition('VS Code (Game Studio)', '/usr/bin/nc', ['-U', sock])],
    }));
  }
}

function deactivate() {
  server?.close();
  for (const f of [sock, info]) try { fs.unlinkSync(f); } catch {}
}

module.exports = { activate, deactivate };
