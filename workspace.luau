--!strict
-- Finds and reads `.tern/workspace.json`, turning it into the tab specs
-- `cx.layout:tab` builds.
--
-- {
--   "name": "webapp",                      -- default: the root's folder name
--   "tabs": [{
--     "name": "dev",                       -- tab name
--     "cwd": "web",                        -- relative to the root (default: the root)
--     "split": "right",                    -- how `panes` divide (default "right")
--     "ratio": 0.7,                        -- the first side's share of the outer split (default half)
--     "panes": [                           -- default: one shell
--       {"command": "npm run dev"},        -- a login shell runs it with -c
--       {"block": "longrun.slow", "args": []},
--       {"url": "https://example.com"},    -- a web page in the pane's place
--       {"git": true},                     -- Tern's git view of the pane's folder
--       {"processes": true},               -- Tern's task manager
--       {"cwd": "api"},                    -- a shell, relative to the tab's cwd
--       {"split": "down", "ratio": 0.5, "panes": [...]}  -- a group, divided its own way
--     ]
--   }]
-- }

local workspace = {}

local FILE = ".tern/workspace.json"
local HOME = tern.getenv("HOME")
local SIDES: { [string]: boolean } = { right = true, down = true, left = true, up = true }

export type Workspace = {
	name: string,
	root: string,
	tabs: { TabSpec },
	-- The tab names, to recognize a restored session's tabs.
	names: { string },
	-- The folder whose file this is, and the file's text.
	source: string,
	text: string,
}

-- `path` without trailing slashes.
local function trim(path: string): string
	local out = string.gsub(path, "(.)/+$", "%1")
	return out
end

-- `path` made absolute against `base`; `~` is the home directory.
function workspace.resolve(base: string, path: string): string
	if path == "~" or string.sub(path, 1, 2) == "~/" then
		if HOME == nil then
			error("HOME is not set, so " .. path .. " can't be resolved", 0)
		end
		return trim(HOME .. string.sub(path, 2))
	end
	if string.sub(path, 1, 1) == "/" then
		return trim(path)
	end
	path = string.gsub(path, "^%./", "")
	if path == "" or path == "." then
		return base
	end
	return trim(if base == "/" then "/" .. path else base .. "/" .. path)
end

-- The nearest directory at or above `dir` holding `.tern/workspace.json`.
function workspace.find(dir: string): string?
	local at: string? = trim(dir)
	while at do
		local candidate = if at == "/" then "/" .. FILE else at .. "/" .. FILE
		if tern.fs.exists(candidate) then
			return at
		end
		if at == "/" then
			return nil
		end
		local up = string.match(at, "^(.*)/[^/]*$")
		at = if up == nil or up == "" then "/" else up
	end
	return nil
end

-- Raises `where: <message>` (no Lua position: the toast shows it as is);
-- `key` names the translated message under `workspace.`.
local function fail(where: string, key: string, args: I18nArgs?): never
	error(string.format("%s: %s", where, tern.i18n.t("workspace." .. key, args)), 0)
end

local function optional_string(value: any, where: string): string?
	if value ~= nil and type(value) ~= "string" then
		fail(where, "must_string")
	end
	return value
end

local function optional_ratio(value: any, where: string): number?
	if value ~= nil and (type(value) ~= "number" or value <= 0 or value >= 1) then
		fail(where, "must_ratio")
	end
	return value
end

local function side(value: any, where: string): Dir
	local name = optional_string(value, where) or "right"
	if not SIDES[name] then
		fail(where, "must_side")
	end
	return name :: Dir
end

local node: (entry: any, cwd: string, where: string) -> TabSpec

-- `list` divided `split`-wise: the first half on one side, the rest on the
-- other, recursively. With an odd count the first side holds fewer panes,
-- so the first pane (often an editor) gets the most room.
local function group(list: { any }, split: Dir, ratio: number?, cwd: string, where: string): TabSpec
	if #list == 0 then
		return {}
	end
	local function range(from: number, to: number): TabSpec
		if from == to then
			return node(list[from], cwd, string.format("%s[%d]", where, from))
		end
		local middle = from + (to - from + 1) // 2 - 1
		return { split = split, range(from, middle), range(middle + 1, to) }
	end
	local spec = range(1, #list)
	if #list > 1 then
		spec.ratio = ratio
	end
	return spec
end

-- One `panes` entry: a group (it has `panes`) or a leaf.
node = function(entry: any, cwd: string, where: string): TabSpec
	if type(entry) ~= "table" then
		fail(where, "must_object")
	end
	local own = optional_string(entry.cwd, where .. ".cwd")
	local here = if own then workspace.resolve(cwd, own) else cwd
	if entry.panes ~= nil then
		if type(entry.panes) ~= "table" then
			fail(where .. ".panes", "must_array")
		end
		local spec = group(
			entry.panes,
			side(entry.split, where .. ".split"),
			optional_ratio(entry.ratio, where .. ".ratio"),
			here,
			where .. ".panes"
		)
		spec.cwd = spec.cwd or here
		return spec
	end
	local command = optional_string(entry.command, where .. ".command")
	local block = optional_string(entry.block, where .. ".block")
	if command and block then
		fail(where, "command_and_block")
	end
	local args: { string }? = nil
	if entry.args ~= nil then
		if block == nil then
			fail(where .. ".args", "args_need_block")
		end
		if type(entry.args) ~= "table" then
			fail(where .. ".args", "args_strings")
		end
		args = {}
		for i, arg in entry.args do
			table.insert(args :: { string }, optional_string(arg, string.format("%s.args[%d]", where, i)) :: string)
		end
	end
	local url = optional_string(entry.url, where .. ".url")
	local git = entry.git == true
	local processes = entry.processes == true
	local fills = (if url then 1 else 0) + (if git then 1 else 0) + (if processes then 1 else 0)
	if fills > 1 or (fills == 1 and (command or block)) then
		fail(where, "fills_pane")
	end
	-- `url` and `view`, the Tern command opening the pane's view, aren't Tern's:
	-- window.luau reads them once the tab is built.
	local view = if git then "new_git_block" elseif processes then "new_task_manager_block" else nil
	return { cwd = here, launch = { command = command, block = block, args = args }, url = url, view = view } :: any
end

-- The workspace at `root` whose file holds `text` (read here or, for a
-- remote project, on its host); raises a readable message when it is
-- malformed. `source` is the file `text` came from when it isn't `root`'s
-- own (a worktree opened with its parent project's workspace).
function workspace.parse(root: string, text: string, source: string?): Workspace
	local path = (source or root) .. "/" .. FILE
	local decoded, data = pcall(tern.json.decode, text)
	if not decoded then
		fail(path, "invalid_json", { reason = tostring(data) })
	end
	if type(data) ~= "table" then
		fail(path, "must_hold_object")
	end
	local folder = string.match(root, "([^/]+)$") or root
	local name = optional_string(data.name, "name") or folder
	if type(data.tabs) ~= "table" or #data.tabs == 0 then
		fail("tabs", "tabs_empty")
	end
	local tabs: { TabSpec } = {}
	local names: { string } = {}
	for i, tab in data.tabs do
		local where = string.format("tabs[%d]", i)
		if type(tab) ~= "table" then
			fail(where, "must_object")
		end
		local cwd = workspace.resolve(root, optional_string(tab.cwd, where .. ".cwd") or ".")
		local panes = tab.panes or {}
		if type(panes) ~= "table" then
			fail(where .. ".panes", "must_array")
		end
		local spec = group(
			panes,
			side(tab.split, where .. ".split"),
			optional_ratio(tab.ratio, where .. ".ratio"),
			cwd,
			where .. ".panes"
		)
		spec.cwd = spec.cwd or cwd
		spec.name = optional_string(tab.name, where .. ".name")
		if spec.name then
			table.insert(names, spec.name :: string)
		end
		table.insert(tabs, spec)
	end
	return { name = name, root = root, tabs = tabs, names = names, source = source or root, text = text }
end

-- The workspace at `root` on this machine, read from `source`'s file when
-- given (a worktree opened with its project's workspace); raises a readable message when
-- the file is missing or malformed.
function workspace.load(root: string, source: string?): Workspace
	local path = (source or root) .. "/" .. FILE
	local ok, text = pcall(tern.fs.read, path)
	if not ok then
		fail(path, "cant_read")
	end
	return workspace.parse(root, text, source)
end

return workspace
