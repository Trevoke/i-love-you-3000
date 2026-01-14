# Directory Completion Design

## Overview

Add bash-style Tab completion to the project selector's path input mode.

## Behavior

1. User types partial path (e.g., `/home/sta`) and presses Tab
2. System expands `~` if present, lists parent directory
3. Filters to **directories only** matching the partial name
4. If one match: complete fully with trailing `/`
5. If multiple: complete to longest common prefix, show candidates below input
6. Tab again cycles through candidates, updating the input buffer
7. Typing any character clears the completion list

## State Changes

Add to `ProjectSelector` struct:
- `completions` - list of matching directory names
- `completion_index` - currently selected completion (for cycling), or nil

## UI

```
  Enter path:
  > /home/stag/src/pro_

  projects/  programs/  prototypes/
```

- Directories shown with trailing `/`
- Currently selected completion highlighted in green
- Max 10 shown, `(+N more)` if truncated
- Footer: `Enter:submit  Tab:complete  Esc:cancel`

## Implementation

1. Add `:completions` and `:completion_index` to defstruct
2. Add `complete_path/1` function for completion logic
3. Add `:tab_complete` update handler
4. Update `{:input_char, _}` and `:backspace` to clear completions
5. Add `render_completions/1` to view
6. Wire Tab key to `{:selector, :tab_complete}` in app.ex input mode
