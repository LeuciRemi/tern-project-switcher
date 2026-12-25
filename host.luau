--!strict
-- projects, host half: runs on the machine that holds a project, for the
-- window half (which can't read that disk or run `git` there). Answers
-- carry data and error codes only; the window half words them.
--
-- { op = "workspace", root, fallback? }
--     -> { text, from } | { missing = true } | { error = "read", path }
--   `root`'s `.tern/workspace.json`, else `fallback`'s; `from` is the root
--   the text came from.
-- { op = "worktrees", root }
--     -> { worktrees = { { path, branch?, head } } } | { error = "git", detail }
--   `root`'s linked worktrees: the main one, bare and prunable entries and
--   folders gone from disk are left out. `branch` is nil for a detached HEAD.
-- { op = "untracked", root }
--     -> { untracked }
--   Whether git says `root`'s `.tern/workspace.json` is not part of the
--   repository (ignored, or never added). False whenever git can't tell: a
--   folder outside any repository, a symbolic link, a failed run.
-- { op = "sync", opened }
--     -> { opened, projects? }
--   Merges the window's dates of last opening (see recent.luau) into this
--   machine's and answers the result, with the projects this machine holds
--   (see discover.luau; nil when its projects.json is malformed).

local discover = require("./discover")
local recent = require("./recent")

local FILE = "/.tern/workspace.json"

-- One `git worktree list --porcelain` block per worktree, blank-line
-- separated, the main worktree first.
local function parse(text: string): { any }
	local out = {}
	local index = 0
	for block in string.gmatch(text .. "\n\n", "(.-)\n\n") do
		if block ~= "" then
			index += 1
			local path = string.match(block, "^worktree ([^\n]+)")
			local head = string.match(block, "\nHEAD (%x+)") or ""
			local branch = string.match(block, "\nbranch refs/heads/([^\n]+)")
			local skip = string.find(block, "\nbare", 1, true) ~= nil or string.find(block, "\nprunable", 1, true) ~= nil
			if index > 1 and path and not skip and tern.fs.exists(path) then
				table.insert(out, { path = path, head = string.sub(head, 1, 7), branch = branch })
			end
		end
	end
	return out
end

tern.on("message", function(ev: any, _cx: any): any
	local data = ev.data
	if type(data) == "table" and data.op == "sync" then
		return { opened = recent.merge(data.opened), projects = discover.read() }
	end
	if type(data) ~= "table" or type(data.root) ~= "string" then
		return { error = "unknown" }
	end
	if data.op == "workspace" then
		for _, root in { data.root, data.fallback } do
			if type(root) == "string" then
				local path = root .. FILE
				if tern.fs.exists(path) then
					local ok, text = pcall(tern.fs.read, path)
					if not ok then
						return { error = "read", path = path }
					end
					return { text = text, from = root }
				end
			end
		end
		return { missing = true }
	elseif data.op == "untracked" then
		local argv = { "git", "--no-optional-locks", "-C", data.root, "status", "--porcelain", "--ignored", "--untracked-files=all", "--", "." .. FILE }
		tern.process.run(argv, { timeout_ms = 5000 }):next(function(result: any, err: any)
			local ok = not err and result ~= nil and result.status == 0
			ev:reply({ untracked = ok and (string.match(result.stdout, "^%?%? ") or string.match(result.stdout, "^!! ")) ~= nil })
		end)
		return nil
	elseif data.op == "worktrees" then
		tern.process.run({ "git", "-C", data.root, "worktree", "list", "--porcelain" }, { timeout_ms = 5000 }):next(
			function(result: any, err: any)
				if err or result == nil or result.status ~= 0 then
					ev:reply({ error = "git", detail = tostring(err or (result and result.stderr) or "") })
					return
				end
				ev:reply({ worktrees = parse(result.stdout) })
			end
		)
		return nil
	end
	return { error = "unknown" }
end)
