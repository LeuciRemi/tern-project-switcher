--!strict
-- When each project was last opened, on any of the machines. Both halves
-- keep the dates in the plugin's store on their machine; the window half
-- exchanges them with the hosts it is connected to, so a machine
-- they all reach passes them between the others.

local recent = {}

local KEY = "opened"

-- Epoch seconds by `recent.key`.
export type Opened = { [string]: number }

-- A project is known by the machine holding it and its session's name.
function recent.key(machine: string, name: string): string
	return string.lower(machine) .. "/" .. name
end

-- The session name in a `recent.key`.
function recent.name(key: string): string
	return string.match(key, "^[^/]*/(.*)$") or key
end

function recent.all(): Opened
	return tern.kv.get(KEY) or {}
end

-- Keeps the latest date of each project between the store and `other`
-- (another machine's answer, unchecked); returns the result.
function recent.merge(other: any): Opened
	local all = recent.all()
	if type(other) ~= "table" then
		return all
	end
	local changed = false
	for key, at in other do
		if type(key) == "string" and type(at) == "number" and at > (all[key] or 0) then
			all[key] = at
			changed = true
		end
	end
	if changed then
		tern.kv.set(KEY, all)
	end
	return all
end

-- Dates `key` as the latest opened, whatever the other machines' clocks say
-- and however quickly projects follow each other.
function recent.touch(key: string)
	local at = os.time()
	for _, other in recent.all() do
		at = math.max(at, other + 1)
	end
	recent.merge({ [key] = at })
end

return recent
