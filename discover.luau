--!strict
-- The projects this machine holds: those its projects.json declares, else
-- the git repositories of the usual code folders. The window half lists the
-- local ones with it, the host half answers the other machines' windows with
-- it: no machine lists another one's projects.
--
-- projects.json, in Tern's configuration directory:
--
-- {
--   "groups": [{
--     "name": "Work",
--     "parents": ["~/work"], "depth": 1,    -- folders whose subfolders are projects
--     "git": true,                          -- git repositories count too
--     "paths": ["~/notes"],                 -- projects themselves
--     "projects": [{"name": "home", "path": "~"}]  -- taken as they are
--   }]
-- }
--
-- A folder is a project when it holds a `.tern/workspace.json`; with `git`,
-- a repository's main checkout is one too (linked worktrees are listed under
-- their project).

local workspace = require("./workspace")

local discover = {}

local FILE = ".tern/workspace.json"
local HOME = tern.getenv("HOME")

-- Folders of the home directory, in any case, whose repositories are listed
-- without a projects.json.
local USUAL: { [string]: boolean } = {
	code = true,
	dev = true,
	developer = true,
	git = true,
	projects = true,
	repos = true,
	src = true,
	workspace = true,
}

-- Tern's configuration directory: projects.json lives there rather than in
-- the plugin's folder, which an update replaces.
local function config_dir(): string
	local set = tern.getenv("TERN_CONFIG_DIR")
	if set then
		return set
	end
	if tern.runtime.os == "macos" then
		return (HOME or "") .. "/Library/Application Support/Tern"
	end
	return (tern.getenv("XDG_CONFIG_HOME") or (HOME or "") .. "/.config") .. "/tern"
end
discover.CONFIG = config_dir() .. "/projects.json"
-- Tern's own list of saved hosts.
discover.HOSTS = config_dir() .. "/hosts"

-- What a missing projects.json stands for.
function discover.defaults(): any
	local parents: { string } = {}
	local ok, names = pcall(tern.fs.list, HOME or "")
	if ok then
		for _, name in names do
			if USUAL[string.lower(name)] then
				table.insert(parents, "~/" .. name)
			end
		end
	end
	if #parents == 0 then
		table.insert(parents, "~/projects")
	end
	return { groups = { { parents = parents, git = true } } }
end

-- `name` is the session a project opens in.
export type Local = { name: string, root: string, group: string? }

function discover.has_workspace(dir: string): boolean
	return tern.fs.exists(dir .. "/" .. FILE)
end

-- The workspace's name, else its folder's.
local function project_name(root: string): string
	local ok, data = pcall(function()
		return tern.json.decode(tern.fs.read(root .. "/" .. FILE))
	end)
	if ok and type(data) == "table" and type(data.name) == "string" and data.name ~= "" then
		return data.name
	end
	return string.match(root, "([^/]+)$") or root
end

local function is_project(dir: string, git: boolean): boolean
	return discover.has_workspace(dir) or (git and tern.fs.exists(dir .. "/.git/HEAD"))
end

-- Projects `depth` levels under `parent`.
local function scan(parent: string, depth: number, git: boolean, out: { string })
	local ok, names = pcall(tern.fs.list, parent)
	if not ok then
		return
	end
	for _, name in names do
		if string.sub(name, 1, 1) ~= "." then
			local dir = parent .. "/" .. name
			if depth > 1 then
				scan(dir, depth - 1, git, out)
			elseif is_project(dir, git) then
				table.insert(out, dir)
			end
		end
	end
end

local function strings(value: any): { string }
	local out: { string } = {}
	if type(value) == "table" then
		for _, item in value do
			if type(item) == "string" then
				table.insert(out, item)
			end
		end
	end
	return out
end

-- nil when projects.json is malformed.
function discover.read(): { Local }?
	local ok, config = pcall(function()
		return if tern.fs.exists(discover.CONFIG) then tern.json.decode(tern.fs.read(discover.CONFIG)) else discover.defaults()
	end)
	if not ok or type(config) ~= "table" or type(config.groups) ~= "table" then
		return nil
	end
	local list: { Local } = {}
	local seen: { [string]: boolean } = {}
	for _, group in config.groups do
		if type(group) == "table" then
			local label = if type(group.name) == "string" then group.name else nil
			local function add(root: string, name: string?)
				if not seen[root] then
					seen[root] = true
					table.insert(list, { name = name or project_name(root), root = root, group = label })
				end
			end
			local git = group.git == true
			for _, path in strings(group.paths) do
				local dir = workspace.resolve("/", path)
				if is_project(dir, git) then
					add(dir)
				end
			end
			for _, entry in (if type(group.projects) == "table" then group.projects else {}) do
				if type(entry) == "table" and type(entry.path) == "string" and type(entry.name) == "string" then
					add(workspace.resolve("/", entry.path), entry.name)
				end
			end
			local roots: { string } = {}
			for _, parent in strings(group.parents) do
				scan(workspace.resolve("/", parent), if type(group.depth) == "number" then group.depth else 1, git, roots)
			end
			for _, root in roots do
				add(root)
			end
		end
	end
	return list
end

return discover
