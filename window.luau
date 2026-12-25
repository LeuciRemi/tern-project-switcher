--!strict
-- projects, window half: switches between projects, one session per project,
-- from a picker ("Switch project…"). Also opens the workspace of the focused
-- pane's directory in the current session, starts new tabs at the root of
-- the workspace the focused pane is in, and names that workspace in a status
-- segment (the widget bar's Plugin segments widget).

local discover = require("./discover")
local recent = require("./recent")
local workspace = require("./workspace")
local t = tern.i18n.t

local EDIT = "plugin.projects.edit"
local HOME = tern.getenv("HOME")
local FILE = ".tern/workspace.json"
-- How many projects the picker's "Recent" group holds.
local RECENT_ROWS = 10
-- How long the picker waits for the other machines' dates of last opening:
-- keys typed meanwhile still go to the focused pane.
local SYNC_MS = 300

-- A workspace this window opened (or found restored), and its tab ids.
type Opened = {
	name: string,
	root: string,
	tabs: { [number]: boolean },
}

-- A remote host of this window: `name` as Tern shows it, `address` as
-- `cx.hosts:add` connects to it, `machine` as it names itself.
type Remote = { name: string, address: string, machine: string }

-- A linked git worktree of a project, as its host half reports it;
-- `branch` is nil for a detached HEAD.
type Worktree = { path: string, head: string, branch: string? }

-- A project, or one of its worktrees, as the picker lists it.
type Project = {
	label: string,
	detail: string,
	group: string,
	current: boolean?,
	root: string,
	remote: Remote?,
	session: (number | string)?,
	-- The session's name: the project's, or the worktree folder's.
	name: string,
	-- A worktree's project root, whose workspace it falls back on.
	parent: string?,
}

-- Opened workspaces by root. Only this window's VM sees it, and a plugin
-- reload starts it empty.
local opened: { [string]: Opened } = {}

local function tilde(path: string): string
	if HOME and path == HOME then
		return "~"
	end
	if HOME and string.sub(path, 1, #HOME + 1) == HOME .. "/" then
		return "~" .. string.sub(path, #HOME + 1)
	end
	return path
end

local function inside(path: string, root: string): boolean
	return path == root or string.sub(path, 1, #root + 1) == root .. "/" or root == "/"
end

-- The opened workspace holding `path`; the deepest root wins when
-- workspaces nest.
local function owner(path: string?): Opened?
	if path == nil then
		return nil
	end
	local best: Opened? = nil
	for root, entry in opened do
		if inside(path, root) and (best == nil or #root > #best.root) then
			best = entry
		end
	end
	return best
end

local function focused_cwd(cx: WindowCx): string?
	local id = cx.session:focused()
	for _, pane in cx.session:panes() do
		if pane.pane == id then
			return pane.cwd
		end
	end
	return nil
end

-- Puts each pane's Tern `view` or `url` page in the place of its shell; a page
-- has the logins of the user's own browser blocks. `tree` is the built tab's
-- layout, shaped like `spec`, and learns the panes of the views; `front` is
-- the leaf of the pane that keeps the focus.
local function fill_panes(cx: WindowCx, name: string, spec: any, tree: any, front: any)
	if spec[1] then
		fill_panes(cx, name, spec[1], tree[1], front)
		fill_panes(cx, name, spec[2], tree[2], front)
		return
	end
	if spec.view then
		-- Tern's own command: unlike `cx.git` and `cx.procs`, it works on a
		-- remote host too. It focuses the block it opens for the focused pane.
		cx.layout:focus(tree.pane)
		cx:command(spec.view)
		local view = cx.session:focused()
		if view and view ~= tree.pane and cx.layout:move(view, tree.pane, "right") then
			cx.layout:close(tree.pane)
			tree.pane = view
		end
		-- The focus stays in this tab: the next one opens after it.
		return
	end
	if spec.url == nil then
		return
	end
	local op = { op = "open", owner = tree.pane, url = spec.url, profile = tern.json.null, how = "beside" }
	;(cx :: any).browser:call(op):next(function(result: any, err: any, cx: WindowCx?)
		if cx == nil then
			return
		end
		if err or result.error then
			cx:toast("error", t("toast.page_failed", { name = name }), tostring(err or result.error.message))
			return
		end
		-- The page is the user's, not a driven one.
		(cx :: any).browser:call({ op = "release", block = result.ok.block })
		-- The shell the tab was built with makes way for the page.
		cx.layout:close(tree.pane)
		-- A docked page takes the focus.
		if tree ~= front then
			cx.layout:focus(front.pane)
		end
	end)
end

-- Builds `w`'s tabs in the shown session and remembers them; returns how
-- many tabs opened and the first one's first pane, which the caller focuses.
local function build(cx: WindowCx, w: workspace.Workspace): (number, number?)
	local entry: Opened = { name = w.name, root = w.root, tabs = {} }
	local count = 0
	local front: any = nil
	-- What couldn't start: a tab whose first pane failed is missing, a
	-- split whose new side failed is left out of its tab.
	local problems: { string } = {}
	for _, spec in w.tabs do
		local tab, err = cx.layout:tab(spec)
		if tab then
			entry.tabs[tab] = true
			count += 1
		end
		if err then
			table.insert(problems, err)
		end
		if tab then
			local root = (cx :: any).session:layout(tab).root
			if front == nil then
				local leaf = root
				while leaf[1] do
					leaf = leaf[1]
				end
				front = leaf
			end
			if not err then
				fill_panes(cx, w.name, spec, root, front)
			end
		end
	end
	if count == 0 then
		local why = if #problems > 0 then table.concat(problems, "; ") else tilde(w.root)
		cx:toast("error", t("toast.no_tabs", { name = w.name }), why)
		return 0, nil
	end
	-- The home workspace would own every path under it: new tabs anywhere
	-- would start at ~ and every pane would carry its segment.
	if w.root ~= HOME then
		opened[w.root] = entry
		-- Panes already inside the root get the segment too.
		tern.chrome.refresh()
	end
	if #problems > 0 then
		cx:toast("error", t("toast.incomplete", { name = w.name }), table.concat(problems, "; "))
	else
		cx:toast(
			"success",
			t("toast.opened", { name = w.name }),
			t("toast.opened_sub", { count = count, path = tilde(w.root) })
		)
	end
	return count, front.pane
end

-- The name `host` gives itself, the same from every window, whatever each
-- one calls it.
local function machine_of(host: any): string
	local hops = host.identity.hops
	return hops[#hops].host
end

-- The connected host of `hosts` that `remote` names, or the local host when
-- `remote` is nil.
local function host_of(hosts: { any }, remote: Remote?): any
	for _, h in hosts do
		if remote == nil then
			if h.kind == "local" then
				return h
			end
		elseif h.state == "connected" and h.address == remote.address then
			return h
		end
	end
	return nil
end

-- Reads the workspace at `root` (file of `source` when given), toasting the
-- problem when it doesn't load.
local function read(cx: WindowCx, root: string, source: string?): workspace.Workspace?
	local ok, result = pcall(workspace.load, root, source)
	if not ok then
		cx:toast("error", t("toast.not_opened"), tostring(result))
		return nil
	end
	return result
end

-- What a pane starts beyond a shell or one of Tern's views.
type Start = { kind: string, text: string, cwd: string }

-- The commands, blocks and pages `spec` starts, added to `out`.
local function starts(spec: any, out: { Start })
	if spec[1] then
		starts(spec[1], out)
		starts(spec[2], out)
		return
	end
	local launch = spec.launch or {}
	if launch.command then
		table.insert(out, { kind = "command", text = launch.command, cwd = spec.cwd })
	elseif launch.block then
		table.insert(out, { kind = "block", text = tern.json.encode({ launch.block, table.unpack(launch.args or {}) }), cwd = spec.cwd })
	elseif spec.url then
		table.insert(out, { kind = "page", text = spec.url, cwd = spec.cwd })
	end
end

-- `text` as rows of `width` narrow characters (wide ones count twice, so no
-- row is cut), everything in it visible: a line break shows as ⏎, a space
-- that starts a row or follows another as ␣, and what isn't plain Latin text
-- (hidden, reordering or very wide characters) as its code.
local function visible(text: string, width: number): { string }
	local rows: { string } = {}
	local row, count = {} :: { string }, 0
	local function add(piece: string, size: number)
		if count + size > width then
			table.insert(rows, table.concat(row))
			row, count = {}, 0
		end
		table.insert(row, piece)
		count += size
	end
	if utf8.len(text) == nil then
		text = string.gsub(text, "[\128-\255]", "?")
	end
	local after_space = true
	for _, code in utf8.codes(text) do
		local space = code == 0x20
		if code == 10 then
			add("⏎", 2)
		elseif space and (after_space or count == 0 or count >= width) then
			add("␣", 2)
		elseif code < 0x20 or (code >= 0x7F and code <= 0xA0) or code == 0xAD or code > 0x24F then
			add(string.format("\\u{%X}", code), 10)
		else
			local char = utf8.char(code)
			add(char, if code > 0x7F or string.find(char, "[%u@%%mw]") then 2 else 1)
		end
		after_space = space
	end
	table.insert(rows, table.concat(row))
	return rows
end

local ROW_CHARS = 56
local TITLE_CHARS = 32
-- The picker draws 200 rows: past this the question can't show everything.
local MAX_ROWS = 150
local KIND_ICONS: { [string]: string } = { command = "terminal", block = "puzzle", page = "globe" }

-- The workspace files the user agreed to run: their text, by machine and
-- folder. A file that changed is asked about again.
local TRUSTED = "trusted"

-- Calls `run` when `w`, whose file is on `host`, may start its programs: it
-- starts none, your global gitignore covers the file, or the user agrees. A
-- file that came with a clone or a branch would otherwise run its commands
-- as soon as the project opens. `shell`, when given, is offered as the other
-- choice. Nothing is called once the user moved to another session.
local function approve(cx: WindowCx, host: any, w: workspace.Workspace, run: (cx: WindowCx) -> (), shell: ((cx: WindowCx) -> ())?)
	local list: { Start } = {}
	for _, spec in w.tabs do
		starts(spec, list)
	end
	local key = machine_of(host) .. ":" .. w.source
	if #list == 0 or (tern.kv.get(TRUSTED) or {})[key] == w.text then
		run(cx)
		return
	end
	local session = (cx :: any).sessions:current().id
	local function moved(cx: WindowCx): boolean
		local now = (cx :: any).sessions:current()
		return now == nil or now.id ~= session
	end
	local function ask(cx: WindowCx)
		-- The harmless choice first: it is the one a stray Enter takes.
		local items: { any } = {
			if shell then { label = t("trust.shell"), icon = "terminal", act = "shell" } else { label = t("trust.cancel"), icon = "x", act = "cancel" },
		}
		local shown: { any } = {}
		for _, start in list do
			local text = if start.cwd == w.root then start.text else "[" .. tilde(start.cwd) .. "] " .. start.text
			-- A longer text fills more rows than that: no need to split it.
			for i, row in visible(string.sub(text, 1, utf8.offset(text, MAX_ROWS * ROW_CHARS + 2) or -1), ROW_CHARS) do
				table.insert(shown, {
					label = row,
					detail = if i == 1 then t("trust." .. start.kind) else nil,
					icon = KIND_ICONS[start.kind],
					group = t("trust.list"),
				})
			end
			if #shown > MAX_ROWS then
				break
			end
		end
		if #shown > MAX_ROWS then
			table.insert(items, { label = t("trust.too_long"), icon = "x-circle", act = "cancel" })
		else
			table.insert(items, { label = t("trust.run"), icon = "play", act = "run" })
			table.move(shown, 1, #shown, #items + 1, items)
		end
		local folder = visible(tilde(w.source), math.huge)[1]
		if #folder > TITLE_CHARS then
			folder = "…" .. string.sub(folder, utf8.offset(folder, 1 - TITLE_CHARS) or 1)
		end
		cx:pick({ items = items, placeholder = t("trust.ask", { path = folder }), icon = "folder" }):next(function(choice: any, _err: any, cx: WindowCx?)
			if choice == nil or cx == nil or moved(cx) or choice.act == "cancel" then
				return
			end
			if choice.act == "run" then
				local trusted = tern.kv.get(TRUSTED) or {}
				trusted[key] = w.text
				tern.kv.set(TRUSTED, trusted)
				run(cx)
			elseif choice.act == "shell" and shell then
				shell(cx)
			else
				ask(cx) -- a row of the list, there to be read
			end
		end)
	end
	;(cx :: any).hosts:send(host.id, { op = "yours", root = w.source }, { timeout_ms = 12000 }):next(function(answer: any, _err: any, cx: WindowCx?)
		if cx == nil or moved(cx) then
			return
		end
		if type(answer) == "table" and answer.yours == true then
			run(cx)
		else
			ask(cx)
		end
	end)
end

local function open_at(cx: WindowCx, root: string)
	local current = opened[root]
	if current then
		cx:toast("info", t("toast.already_open", { name = current.name }), tilde(root))
		return
	end
	local w = read(cx, root)
	if w then
		approve(cx, host_of((cx :: any).hosts:list(), nil), w, function(cx: WindowCx)
			if opened[root] then
				return -- asked for twice while git answered
			end
			local _, front = build(cx, w)
			if front then
				cx.layout:focus(front)
			end
		end)
	end
end

-- A project of this machine, or of a remote one, before its session is
-- looked up.
type Found = { name: string, root: string, group: string, remote: Remote? }

-- What the remote hosts answered last, by address, so that their projects
-- keep their palette rows (which connect their host) while they are not
-- connected. The picker leaves those out.
type Answers = { [string]: { name: string, machine: string, projects: { discover.Local } } }
local HOSTS = "hosts"

local function answers(): Answers
	return tern.kv.get(HOSTS) or {}
end

-- The addresses of Tern's saved hosts (`tern remote hosts`), one
-- `address[<tab>name]` a line: a host forgotten there leaves the picker.
local function saved(): { [string]: boolean }
	local out: { [string]: boolean } = {}
	local ok, text = pcall(tern.fs.read, discover.HOSTS)
	if ok then
		for line in string.gmatch(text, "[^\r\n]+") do
			local address = string.match(line, "^[^#%s]%S*")
			if address then
				out[address] = true
			end
		end
	end
	return out
end

-- The projects this machine holds, then those each saved host answered,
-- under headings naming it; nil when this machine's projects.json is
-- malformed.
local function find_all(): { Found }?
	local own = discover.read()
	if own == nil then
		return nil
	end
	local list: { Found } = {}
	for _, p in own do
		table.insert(list, { name = p.name, root = p.root, group = p.group or t("group.default") })
	end
	local all, kept = answers(), saved()
	local addresses: { string } = {}
	for address in all do
		if kept[address] then
			table.insert(addresses, address)
		end
	end
	table.sort(addresses, function(a, b)
		return all[a].name < all[b].name
	end)
	for _, address in addresses do
		local host = all[address]
		local remote: Remote = { name = host.name, address = address, machine = host.machine }
		for _, p in host.projects do
			local group = t("group.remote", { host = host.name, group = p.group or t("group.default") })
			table.insert(list, { name = p.name, root = p.root, group = group, remote = remote })
		end
	end
	return list
end

-- The window's hosts and sessions at one moment. Listing them is slow enough
-- that doing it for each project overruns Tern's 50 ms on a slow machine: a
-- loop over the projects looks once.
type Look = { hosts: { any }, sessions: { any } }

local function look(cx: WindowCx): Look
	return { hosts = (cx :: any).hosts:list(), sessions = (cx :: any).sessions:list() }
end

-- The session of `sessions` named `name` on `host`, if open.
local function session_on(sessions: { any }, host: any, name: string): any
	if host == nil then
		return nil
	end
	for _, s in sessions do
		if s.name == name and s.host == host.id then
			return s
		end
	end
	return nil
end

-- `found` paired with its session in this window when one is open.
local function project(at: Look, found: Found): Project
	local s = session_on(at.sessions, host_of(at.hosts, found.remote), found.name)
	local where = if found.remote then found.remote.name .. ":" .. found.root else tilde(found.root)
	return {
		label = found.name,
		detail = (if s then t("picker.open") else "") .. where,
		group = found.group,
		current = if s and s.current then true else nil,
		root = found.root,
		remote = found.remote,
		session = if s then s.id else nil,
		name = found.name,
	}
end

-- A worktree's folder name: the session it opens in.
local function folder(path: string): string
	return string.match(path, "([^/]+)$") or path
end

-- "branch", or "a1b2c3d (detached)" for a detached HEAD.
local function branch_label(wt: Worktree): string
	return wt.branch or t("worktree.detached", { sha = wt.head })
end

-- `wt` of project `found`, with its session in this window when one is open.
local function worktree(at: Look, found: Found, wt: Worktree): Project
	local name = folder(wt.path)
	local s = session_on(at.sessions, host_of(at.hosts, found.remote), name)
	local where = if found.remote then found.remote.name .. ":" .. wt.path else tilde(wt.path)
	return {
		label = t("worktree.label", { project = found.name, branch = branch_label(wt) }),
		detail = (if s then t("picker.open") else "") .. where,
		group = found.group,
		current = if s and s.current then true else nil,
		root = wt.path,
		remote = found.remote,
		session = if s then s.id else nil,
		name = name,
		parent = found.root,
	}
end

-- Creates `p`'s session on `host` (connected) with `w`'s tabs, or one shell
-- when `w` is nil.
local function create_on(cx: WindowCx, host: any, p: Project, w: workspace.Workspace?)
	-- `create` makes the session on the shown host.
	if (cx :: any).hosts:current().id ~= host.id then
		(cx :: any).hosts:switch(host.id)
	end
	;(cx :: any).sessions:create({ name = p.name, cwd = p.root })
	if w then
		-- The new session starts with one shell; the workspace's tabs replace it.
		local first = cx.session:focused()
		local _, front = build(cx, w)
		if front then
			if first then
				cx.layout:close(first)
			end
			-- Last: splits and the close above move the focus.
			cx.layout:focus(front)
		end
	end
end

-- The folders `spec` gives panes outside `root`, added to `out`.
local function outside(spec: any, root: string, out: { string })
	if spec[1] then
		outside(spec[1], root, out)
		outside(spec[2], root, out)
	elseif spec.cwd and not inside(spec.cwd, root) then
		table.insert(out, spec.cwd)
	end
end

-- Takes the focused shell of the shown session back to `root`. Left alone
-- when it runs a program, an ssh included, isn't a shell, or sits in a folder
-- `w` gives a pane outside the project.
local function go_to_root(cx: WindowCx, root: string, w: workspace.Workspace?)
	local id = cx.session:focused()
	local pane = if id then cx.session:pane(id) else nil
	if pane == nil or not pane.at_prompt or pane.running or pane.cwd == "" or pane.cwd == root then
		return
	end
	local kept: { string } = {}
	if w then
		for _, spec in w.tabs do
			outside(spec, root, kept)
		end
	end
	for _, dir in kept do
		if inside(pane.cwd, dir) and not inside(pane.cwd, root) then
			return
		end
	end
	-- Ctrl+E Ctrl+U first: a half-typed command must not run with the `cd`.
	-- The leading space keeps it out of the history of shells set to skip those.
	local quoted = "'" .. string.gsub(root, "'", "'\\''") .. "'"
	cx:run(pane.pane, "\x05\x15 cd -- " .. quoted .. "\r")
end

-- Calls `done` with the workspace of `p`: `p.root`'s own
-- `.tern/workspace.json`, else (a worktree) its project's, with the panes that
-- name no `cwd` starting at `p.root`; nil without one. A remote project's file
-- is read by this plugin's host half there. A local file that doesn't load
-- toasts and `done` isn't called.
local function with_workspace(cx: WindowCx, host: any, p: Project, done: (cx: WindowCx, w: workspace.Workspace?) -> ())
	if p.remote == nil then
		local source = if discover.has_workspace(p.root) then p.root elseif p.parent and discover.has_workspace(p.parent) then p.parent else nil
		if source == nil then
			done(cx, nil)
			return
		end
		local w = read(cx, p.root, source)
		if w then
			done(cx, w)
		end
		return
	end
	;(cx :: any).hosts:send(host.id, { op = "workspace", root = p.root, fallback = p.parent }):next(function(answer: any, err: any, cx: WindowCx?)
		if cx == nil then
			return
		end
		local w: workspace.Workspace? = nil
		if err or type(answer) ~= "table" or answer.error then
			-- No host half there (plugin not installed) or a read error: the
			-- project still opens, as one shell.
			local why = if type(answer) == "table" and answer.error == "read"
				then t("error.read", { path = tostring(answer.path) })
				else tostring(err or (answer and answer.error) or t("error.no_answer"))
			cx:toast("info", t("toast.not_read", { name = p.name }), why)
		elseif answer.text then
			local from = tostring(answer.from)
			local ok, result = pcall(workspace.parse, p.root, answer.text, if from ~= p.root then from else nil)
			if ok then
				w = result
			else
				cx:toast("error", t("toast.not_opened"), tostring(result))
			end
		end
		done(cx, w)
	end)
end

-- On `host` (connected): shows the session named `p.name`, its focused shell
-- back at `p.root`, or creates it the first time with the workspace's tabs,
-- one shell without a workspace.
local function show_on(cx: WindowCx, host: any, p: Project)
	local existing = session_on((cx :: any).sessions:list(), host, p.name)
	if existing then
		(cx :: any).sessions:switch(existing.id)
		with_workspace(cx, host, p, function(cx: WindowCx, w: workspace.Workspace?)
			-- A remote answer can come after the user moved on.
			local s = session_on((cx :: any).sessions:list(), host, p.name)
			if p.remote == nil or (s and s.current) then
				go_to_root(cx, p.root, w)
			end
		end)
		return
	end
	with_workspace(cx, host, p, function(cx: WindowCx, w: workspace.Workspace?)
		if w == nil then
			create_on(cx, host, p, nil)
			return
		end
		-- The opened workspace takes the session's name, not its parent project's.
		w.name = p.name
		approve(cx, host, w, function(cx: WindowCx)
			create_on(cx, host, p, w)
		end, function(cx: WindowCx)
			create_on(cx, host, p, nil)
		end)
	end)
end

-- Shows the project's session, connecting its remote host first if needed.
local function switch_to(cx: WindowCx, p: Project)
	local host = host_of((cx :: any).hosts:list(), p.remote)
	if host or p.remote == nil then
		show_on(cx, host, p)
		return
	end
	local remote = p.remote :: Remote
	cx:toast("info", t("toast.connecting", { name = remote.name }), remote.address)
	;(cx :: any).hosts:add(remote.address):next(function(_added: any, err: any, cx: WindowCx?)
		if cx == nil then
			return
		end
		local connected = host_of((cx :: any).hosts:list(), remote)
		if err or connected == nil then
			cx:toast("error", t("toast.connect_failed", { name = remote.name }), tostring(err or t("error.host_not_listed")))
			return
		end
		show_on(cx, connected, p)
	end)
end

-- Linked worktrees by project (host name and root), as the last host half
-- answer listed them. Only this window's VM sees it.
local worktrees: { [string]: { Worktree } } = {}
-- Projects with a listing under way, so a refresh never stacks requests.
local pending: { [string]: boolean } = {}
-- The projects the palette rows were last registered for.
local known: { Found } = {}

local function key_of(f: Found): string
	return (if f.remote then f.remote.name else "") .. "\0" .. f.root
end

-- One palette row per project and per worktree ("Project website", group
-- "Projects · Work"), so the palette's search finds them by name. Rows of
-- projects and worktrees gone from disk stay until the plugin reloads.
local function register(found: { Found })
	known = found
	for _, f in found do
		local key = if f.remote then f.remote.name .. "-" .. f.name else f.name
		local id = "go-" .. string.gsub(key, "[^%w_-]", "_")
		local group = t("group.projects", { group = f.group })
		tern.command({
			id = id,
			title = if f.remote
				then t("command.project_remote", { name = f.name, host = f.remote.name })
				else t("command.project", { name = f.name }),
			description = if f.remote then f.remote.name .. ":" .. f.root else tilde(f.root),
			icon = "folder",
			group = group,
			run = function(cx: WindowCx)
				switch_to(cx, project(look(cx), f))
			end,
		})
		for _, wt in worktrees[key_of(f)] or {} do
			tern.command({
				id = id .. "-wt-" .. string.gsub(folder(wt.path), "[^%w_-]", "_"),
				title = t("command.worktree", { project = f.name, branch = branch_label(wt) }),
				description = if f.remote then f.remote.name .. ":" .. wt.path else tilde(wt.path),
				icon = "folder",
				group = group,
				run = function(cx: WindowCx)
					switch_to(cx, worktree(look(cx), f, wt))
				end,
			})
		end
	end
end

-- Asks each project's machine (one `git worktree list` per project, in its
-- host half; the local machine's too) for its linked worktrees, then
-- registers the new rows. Never waits: the picker shows what the previous
-- answer cached. Remote hosts not connected are skipped, as are machines
-- without the plugin's host half (the project shows no worktrees).
local function refresh(cx: WindowCx, found: { Found })
	local hosts = (cx :: any).hosts:list()
	for _, f in found do
		local host = host_of(hosts, f.remote)
		local key = key_of(f)
		if host and not pending[key] then
			pending[key] = true
			;(cx :: any).hosts:send(host.id, { op = "worktrees", root = f.root }, { timeout_ms = 10000 }):next(function(answer: any, _err: any, _cx: WindowCx?)
				pending[key] = nil
				-- A project that isn't a git checkout answers an error: no worktrees.
				local list: { Worktree } = if type(answer) == "table" and type(answer.worktrees) == "table" then answer.worktrees else {}
				local old = worktrees[key]
				worktrees[key] = list
				if (#list > 0 or (old and #old > 0)) and (old == nil or tern.json.encode(old) ~= tern.json.encode(list)) then
					register(known)
				end
			end)
		end
	end
end

register(find_all() or {})

-- Keeps the projects `host` answered; returns whether they changed.
local function store(host: any, projects: { discover.Local }): boolean
	local all = answers()
	local entry = { name = host.name, machine = machine_of(host), projects = projects }
	local old = all[host.address]
	if old and tern.json.encode(old) == tern.json.encode(entry) then
		return false
	end
	all[host.address] = entry
	tern.kv.set(HOSTS, all)
	return true
end

-- Exchanges the dates of last opening with every connected remote host and
-- asks it for its projects, then calls `done`: at once without such a host,
-- else when each one answered or let `timeout_ms` pass.
local function sync(cx: WindowCx, timeout_ms: number, done: ((cx: WindowCx) -> ())?)
	local hosts = (cx :: any).hosts
	local left = 1
	local function answered(cx: WindowCx?)
		left -= 1
		if left == 0 and done and cx then
			done(cx)
		end
	end
	for _, h in hosts:list() do
		if h.kind ~= "local" and h.state == "connected" then
			left += 1
			hosts:send(h.id, { op = "sync", opened = recent.all() }, { timeout_ms = timeout_ms }):next(function(answer: any, _err: any, cx: WindowCx?)
				-- A host without this plugin answers an error: nothing to keep.
				if type(answer) == "table" then
					recent.merge(answer.opened)
					if type(answer.projects) == "table" and store(h, answer.projects) and cx then
						register(find_all() or {})
						refresh(cx, known)
					end
				end
				answered(cx)
			end)
		end
	end
	answered(cx)
end

-- The session this window showed at the last look.
local shown: (number | string)? = nil

-- Dates the shown session when it changed, however it was opened (picker,
-- palette, Tern's own session list).
local function track(cx: WindowCx)
	local s = (cx :: any).sessions:current()
	if s == nil or s.id == shown then
		return
	end
	for _, h in (cx :: any).hosts:list() do
		if h.id == s.host then
			shown = s.id
			recent.touch(recent.key(machine_of(h), s.name))
			sync(cx, 10000)
			return
		end
	end
end

-- `list` with the projects last opened, on any machine, first, under their
-- own heading; the others keep their order and group. The project already
-- shown stays among them, so the first row is the one to go back to.
local function recent_first(at: Look, list: { Project }): { Project }
	local here = machine_of(host_of(at.hosts, nil))
	local function key(p: Project): string
		return recent.key(if p.remote then p.remote.machine else here, p.name)
	end
	local listed: { [string]: boolean } = {}
	for _, p in list do
		listed[key(p)] = true
	end
	local dates = recent.all()
	-- Projects opened from a disk this machine doesn't list date their
	-- namesake here (a clone of the same project).
	local elsewhere: { [string]: number } = {}
	for k, at in dates do
		if not listed[k] then
			local name = recent.name(k)
			elsewhere[name] = math.max(at, elsewhere[name] or 0)
		end
	end
	local dated: { { project: Project, at: number, index: number } } = {}
	for i, p in list do
		local at = math.max(dates[key(p)] or 0, elsewhere[p.name] or 0)
		if at > 0 and not p.current then
			table.insert(dated, { project = p, at = at, index = i })
		end
	end
	table.sort(dated, function(a, b)
		if a.at ~= b.at then
			return a.at > b.at
		end
		return a.index < b.index
	end)
	local out: { Project } = {}
	local moved: { [number]: boolean } = {}
	for i = 1, math.min(RECENT_ROWS, #dated) do
		local entry = dated[i]
		entry.project.group = t("group.recent")
		moved[entry.index] = true
		table.insert(out, entry.project)
	end
	for i, p in list do
		if not moved[i] then
			table.insert(out, p)
		end
	end
	return out
end

-- The panes whose agent's last turn failed: a pane's alert doesn't say what
-- raised it. Only this window's VM sees it, and a plugin reload starts it
-- empty.
local failures: { [number]: boolean } = {}

-- Adds to each label how many agents of the project's session are working
-- (⚡), wait for an answer (✋), finished (✅) and failed (❌). The last two
-- show as long as Tern keeps the pane's alert, so they come and go with its
-- notifications; other idle ones don't show. A thin space keeps the wide
-- emoji off its number.
local function count_agents(cx: WindowCx, list: { Project })
	local alerts: { [number]: boolean } = {}
	for _, pane in cx.session:panes() do
		if pane.alert then
			alerts[pane.pane] = true
		end
	end
	local working: { [number | string]: number } = {}
	local waiting: { [number | string]: number } = {}
	local done: { [number | string]: number } = {}
	local failed: { [number | string]: number } = {}
	for _, agent in (cx :: any).agents:list() do
		local counts = if agent.state == "working"
			then working
			elseif agent.state == "waiting_input" then waiting
			elseif agent.state ~= "idle" or not alerts[agent.pane] then nil
			elseif failures[agent.pane] then failed
			else done
		if counts then
			counts[agent.session] = (counts[agent.session] or 0) + 1
		end
	end
	for _, p in list do
		if p.session then
			if working[p.session] then
				p.label ..= "  ⚡\u{2009}" .. working[p.session]
			end
			if waiting[p.session] then
				p.label ..= "  ✋\u{2009}" .. waiting[p.session]
			end
			if done[p.session] then
				p.label ..= "  ✅\u{2009}" .. done[p.session]
			end
			if failed[p.session] then
				p.label ..= "  ❌\u{2009}" .. failed[p.session]
			end
		end
	end
end

-- Tern draws a plugin's picker small, over the focused pane, with nothing
-- behind it. These rules give this one the place, size, dimmed window and
-- motion of Tern's command palette, from the palette's own values
-- (`palette.css`, `overlays.css`). `%s` is the picker's accessible name, its
-- placeholder: other pickers keep Tern's look. The dock layout grows its
-- palette out of the dock, which a picker over a pane can't do.
local PICKER_CSS = [[
html:not(.lay-dock) #pick.anchored:has(> .tn-pk[aria-label="%s"]) {
	--leave: var(--leave-modal);
	background: var(--modal-dim);
	backdrop-filter: var(--modal-dim-filter);
	> .tn-pk {
		/* Tern places the picker with inline styles. */
		left: 50%% !important;
		top: 12vh !important;
		width: min(640px, calc(100vw - 48px));
		transform: translateX(-50%%) !important;
		.ck-list {
			max-height: min(460px, 58vh, calc(88vh - 151px + 24px / var(--tn-zoom, 1)));
		}
	}
	&:not(.closing) > .tn-pk {
		animation: none;
		> * {
			animation: none;
		}
	}
}
]]

-- Registered again on a locale change: the palette keeps the old titles.
local function register_commands()
	tern.css("picker", string.format(PICKER_CSS, t("command.switch")))
	tern.command({
		id = "switch",
		title = t("command.switch"),
		icon = "folder",
		run = function(cx: WindowCx)
			sync(cx, SYNC_MS, function(cx: WindowCx)
				local found = find_all()
				if found == nil then
					cx:toast("error", t("toast.not_listed"), t("toast.not_listed_sub", { path = tilde(discover.CONFIG) }))
					return
				end
				local at = look(cx)
				local list: { Project } = {}
				for _, f in found do
					-- A machine that is off or not connected leaves the picker.
					if host_of(at.hosts, f.remote) then
						table.insert(list, project(at, f))
						for _, wt in worktrees[key_of(f)] or {} do
							table.insert(list, worktree(at, f, wt))
						end
					end
				end
				if #list == 0 then
					cx:toast("info", t("toast.no_projects"), t("toast.no_projects_sub"))
					return
				end
				-- New projects get their palette rows too, once the picker is up:
				-- a callback of its own has its own 50 ms.
				tern.timer(0, function(cx: WindowCx?)
					if cx then
						register(found)
						refresh(cx, found)
					end
				end)
				count_agents(cx, list)
				cx:pick({ items = recent_first(at, list) :: any, placeholder = t("command.switch"), icon = "folder", action = t("picker.action") })
					:next(function(choice: any, _err: any, cx: WindowCx?)
						if choice and cx then
							switch_to(cx, choice :: Project)
						end
					end)
			end)
		end,
	})

	tern.command({
		id = "open",
		title = t("command.open"),
		icon = "folder",
		run = function(cx: WindowCx)
			local cwd = focused_cwd(cx)
			local root = if cwd then workspace.find(cwd) else nil
			if root == nil then
				cx:toast("error", t("toast.no_workspace"), t("toast.no_workspace_sub", { path = tilde(cwd or t("toast.this_pane")) }))
				return
			end
			open_at(cx, root)
		end,
	})

	tern.command({
		id = "folders",
		title = t("command.folders"),
		icon = "folder",
		run = function(cx: WindowCx)
			-- Starts from what the picker listed without the file.
			if not tern.fs.exists(discover.CONFIG) then
				tern.fs.write(discover.CONFIG, tern.json.encode(discover.defaults(), true) .. "\n")
			end
			cx:open(discover.CONFIG, "beside")
		end,
	})

	tern.command({
		id = "edit",
		title = t("command.edit"),
		icon = "folder",
		run = function(cx: WindowCx)
			local cwd = focused_cwd(cx)
			local root = if cwd then workspace.find(cwd) else nil
			if root == nil then
				cx:toast("error", t("toast.no_workspace"), t("toast.no_workspace_sub", { path = tilde(cwd or t("toast.this_pane")) }))
				return
			end
			cx:open(root .. "/" .. FILE, "beside")
		end,
	})
end
register_commands()

tern.on("locale", function(_ev: LocaleEvent, _cx: WindowCx)
	register_commands()
	register(known)
end)

-- Worktrees are listed once the window is up, so the first picker has them.
tern.on("window_start", function(cx: WindowCx)
	refresh(cx, known)
	track(cx)
end)

tern.on("focus", function(_ev: FocusEvent, cx: WindowCx)
	track(cx)
end)

-- A new turn forgets how the last one ended. The result comes before or
-- after the change to idle, which therefore leaves it alone.
tern.on("agent_state", function(ev: AgentStateEvent, _cx: WindowCx)
	if ev.new ~= "idle" then
		failures[ev.pane] = nil
	end
end)

tern.on("agent_finished", function(ev: AgentFinishedEvent, _cx: WindowCx)
	failures[ev.pane] = if ev.result == "failed" then true else nil
end)

tern.on("tab_closed", function(ev: TabEvent, _cx: WindowCx)
	for root, entry in opened do
		if entry.tabs[ev.tab] then
			entry.tabs[ev.tab] = nil
			if next(entry.tabs) == nil then
				opened[root] = nil -- the last of its tabs closed
				tern.chrome.refresh()
			end
		end
	end
end)

-- A new tab from a pane inside an opened workspace starts at its root;
-- anywhere else the built-in runs (returning false).
tern.override("new_tab", function(cx: WindowCx): boolean
	local entry = owner(focused_cwd(cx))
	if entry == nil then
		return false
	end
	return cx.layout:new_tab({ cwd = entry.root }) ~= nil
end)

-- Pure: reads only `opened`, never the disk. Tern caches the answer per
-- pane input, so every change to `opened` calls `tern.chrome.refresh()`.
tern.chrome.status(function(pane: PaneInfo): { StatusSegment }?
	local entry = owner(pane.cwd)
	if entry == nil then
		return nil
	end
	return { { text = entry.name, icon = "folder", command = EDIT } }
end)
