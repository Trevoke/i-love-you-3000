---
name: Create Beads
description: Break plan into parallelizable bead units
---

# Create Beads

Parse implementation plan and create bead files for parallel execution.

## Process

1. Read the implementation plan
2. Identify independent task groups
3. Create .beads/*.md files for each group
4. Define dependencies between beads

## Output

Bead files in `.beads/` directory
