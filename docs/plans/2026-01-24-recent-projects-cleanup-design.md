# Recent Projects Cleanup Design

## Overview

Add the ability to remove projects from the recent projects list in the project picker UI.

## Problem

The recent projects list accumulates stale entries:
- Projects that no longer exist on disk
- Directories opened by mistake
- Old projects you're done working with

Currently there's no way to remove them - they only age out when newer ones push them off the 20-item limit.

## Solution

### UI Flow

**Normal state:** Recent Projects panel unchanged - clickable project buttons with timestamps.

**Edit mode toggle:** Pencil icon in panel header (right side). Clicking enters edit mode.

**Edit mode:**
- Header checkbox for select/deselect all (indeterminate when some selected)
- Checkbox appears left of each project row
- Clicking row toggles checkbox (doesn't navigate)
- Header shows "N selected" count
- Bottom action bar: "Cancel" and "Delete Selected" buttons
- Delete button disabled until ≥1 selected
- Open Project section remains functional (not blocked by edit mode)

**Deletion:** Clicking "Delete Selected" removes checked projects and exits edit mode. No confirmation modal - explicit checkbox selection provides sufficient friction.

**After deletion:**
- Exits edit mode automatically
- If all projects deleted, shows "No recent projects" empty state immediately

### Data Flow

```
┌─────────────────────────────────────────────────────────────┐
│                    ProjectPickerLive                         │
│                                                             │
│  State:                                                     │
│  ├── edit_mode: boolean                                     │
│  └── selected_paths: MapSet                                 │
│                                                             │
│  Events:                                                    │
│  ├── toggle_edit_mode → flip mode, clear selections        │
│  ├── toggle_project_selection → add/remove from MapSet     │
│  └── delete_selected → call remove/1, refresh, exit mode   │
└─────────────────────────────────────────────────────────────┘
                              │
                              ▼
┌─────────────────────────────────────────────────────────────┐
│                    RecentProjects                            │
│                                                             │
│  New function:                                              │
│  └── remove(paths) → filter out paths, write JSON          │
└─────────────────────────────────────────────────────────────┘
                              │
                              ▼
                ~/.config/orchestrator/recent.json
```

### Backend Changes

Add to `RecentProjects` module:

```elixir
def remove(paths) when is_list(paths) do
  projects = list()
  paths_set = MapSet.new(paths)

  updated = Enum.reject(projects, &(&1.path in paths_set))

  File.write!(recent_file(), Jason.encode!(Enum.map(updated, &to_map/1)))
  :ok
end
```

### LiveView Changes

**New assigns:**

```elixir
|> assign(:edit_mode, false)
|> assign(:selected_paths, MapSet.new())
```

**New events:**

- `toggle_edit_mode` - Flip `:edit_mode`, clear `:selected_paths`
- `toggle_project_selection` - Add/remove path from MapSet
- `toggle_select_all` - Select all if any unselected, deselect all if all selected
- `delete_selected` - Call `RecentProjects.remove/1`, refresh list, exit mode

### Visual Design

**Edit button:**
- Pencil icon (✎) right of "Recent Projects" title
- Muted gray, brightens on hover
- Changes to "Done" in edit mode

**Header checkbox (select all):**
- Appears left of "Recent Projects" title in edit mode
- Unchecked: none selected
- Checked: all selected
- Indeterminate (-): some selected
- Click toggles between all/none

**Row checkboxes:**
- Dark theme styling
- Left of folder icon
- Smooth transition on mode change

**Action bar (edit mode):**
- Cancel button (gray, left)
- Delete Selected (N) button (red, right, shows count)
- Delete disabled when nothing selected

**Row behavior in edit mode:**
- Click toggles checkbox
- Selected rows get subtle highlight

## Success Criteria

1. Can enter edit mode via pencil icon
2. Can select multiple projects via checkboxes
3. Can select/deselect all via header checkbox
4. Header checkbox shows indeterminate state when some (not all) selected
5. Delete Selected removes all checked projects and exits edit mode
6. Cancel exits without changes
7. Edit mode not visible when list is empty
8. Deleting all projects shows empty state immediately
9. Open Project section remains usable during edit mode
