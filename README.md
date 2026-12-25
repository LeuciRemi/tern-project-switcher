# Project switcher for Tern

A [Tern](https://stencil.so/tern) plugin that switches between your projects, one session per project, on this machine and on every host connected to your window.

<img src="docs/picker.png" alt="The picker: recently opened projects first, with the number of agents working, waiting, finished and failed in each, then the projects of this machine and those of a remote host" width="576">

- **One session per project**: choosing a project shows its session, or creates it the first time.
- **Back at the root**: when you choose a project again, its focused shell returns to the project's folder. A shell running a program is left alone, so are the other panes, and so is a shell in a folder outside the project that the workspace gives one of its panes.
- **Recent first**: the 10 projects you opened last, on any of your machines and in any way, come on top. The project already on screen stays in its group, so the first row is the one to go back to.
- **Every machine**: each host connected in Tern lists its own projects. The projects of a machine that is off or not connected are left out until it is connected again.
- **Agents**: `⚡2` after a name means two agents are working there, `✋1` that one waits for your answer, `✅1` that one finished and `❌1` that one failed. The last two follow Tern's notifications: they go away when you clear those, shortly after you are back on the agent's pane, or when it starts again.
- **Git worktrees**: linked worktrees are listed under their project as `project › branch`, each with its own session.
- **Workspaces**: a project can describe its tabs, splits, commands, git views, task managers and web pages in `.tern/workspace.json`; its session opens with them.
- **Command palette**: every project and worktree also has its own row (**Project website**). A saved host that is not connected keeps the rows of its last known projects, and choosing one connects it.

## Requirements

- Tern with plugin support, on macOS or Linux (developed and tested with Tern 1.0.1).
- `git` on the machines that hold your projects, for worktrees.
- On Linux, `url` panes need the web engine of Tern's browser blocks (WPE WebKit or WebKitGTK).

## Install

Run this in a Tern pane:

```sh
tern plugin install github.com/LeuciRemi/tern-project-switcher
```

For the projects of a remote host, also run it in a pane on that host.

Then give **Switch project…** a shortcut in Tern's `settings.json`, for example `alt+o` on Linux or `cmd+o` on macOS:

```json
{ "keybinds": { "alt+o": "plugin.projects.switch" } }
```

To update, run the install command again with `--force`. Your settings are kept.

## Choose your projects

Without any setting, the plugin lists the git repositories directly under the folders of your home named `code`, `dev`, `Developer`, `git`, `projects`, `repos`, `src` or `workspace`.

To choose them yourself, run **Edit project folders** from the command palette. It opens `projects.json`, which sits next to Tern's `settings.json` (`~/.config/tern` on Linux, `~/Library/Application Support/Tern` on macOS):

```json
{
  "groups": [
    { "name": "Work", "parents": ["~/work"], "git": true },
    { "name": "Clients", "parents": ["~/clients"], "depth": 2 },
    { "name": "Personal", "projects": [{ "name": "notes", "path": "~/notes" }] }
  ]
}
```

| Key | Meaning |
| --- | --- |
| `name` | The group's heading |
| `parents` | Folders whose subfolders are projects |
| `depth` | How many levels under `parents` the projects are (default 1) |
| `git` | `true`: a git repository is a project. Otherwise only folders with a `.tern/workspace.json` are |
| `paths` | Folders that are projects themselves, under the same rule |
| `projects` | Folders taken as they are, with the name of their session |

Each machine only describes its own projects: a remote host has its own `projects.json`, or the default folders. The next time you open the picker, it shows what changed.

## Describe a workspace

<img src="docs/workspace.png" alt="The session of a project opened with its workspace: a shell on the left, a dev server and tests on the right, and a second tab" width="800">

This `.tern/workspace.json`, at the project's root, opens the session above:

```json
{
  "name": "website",
  "tabs": [
    {
      "name": "dev",
      "split": "right",
      "ratio": 0.6,
      "panes": [
        {},
        {
          "split": "down",
          "panes": [
            { "command": "npm run dev; exec bash" },
            { "command": "npm test -- --watch; exec bash" }
          ]
        }
      ]
    },
    { "name": "logs" }
  ]
}
```

- `name`: the session's name (default: the folder's).
- `tabs`: each has a `name`, a `cwd` relative to the project, and `panes` divided by `split` (`right`, `down`, `left` or `up`). `ratio` is the first side's share. The first pane has the focus.
- A pane is `{}` for a shell, `{"command": "…"}`, or `{"block": "plugin.block", "args": []}`, with its own `cwd` if needed. With `panes` it is a group, divided its own way.
- A pane with `"url": "https://…"`, and no `command` or `block`, is that page, signed in like your own browser blocks.
- A pane with `"git": true`, and no `command` or `block`, is Tern's git view of its folder, on the project's machine. Outside a repository it stays a shell.
- A pane with `"processes": true`, and no `command` or `block`, is Tern's task manager, on the project's machine.

A workspace file that came with a project you just cloned may hold commands you never read: before running them, the plugin lists them and asks. It asks again when the file changes, and never for a file at the root of a repository that your global gitignore covers: add `.tern/` to it for the ones you write. A file too long to be listed only runs that way.

A worktree without this file uses its project's. Without any, the session opens on one shell.

New tabs opened from a pane inside such a workspace start at the project's root. **Open workspace here** opens the tabs of the current folder's workspace in the current session, and **Edit workspace file** opens the file.

## Good to know

- A project's session is found by its name: give two projects of the same machine different names.
- Agents are counted in the sessions this window sees, when the picker opens. `✅` and `❌` count the idle agents whose pane has a Tern alert you have not seen, so any other alert there, such as a bell, also shows `✅`. A failure shows `✅` if the agent does not report it to Tern, or once the plugin has reloaded.
- In a workspace opened from another machine, avoid `~` in `cwd`: it stands for the home of the machine showing the window.
- The dates of last opening and the names and paths of your projects travel only between your own machines, over Tern's connections to them.

## Languages

The plugin follows Tern's language: English and French (`locales/`).

## License

[MIT](LICENSE)
