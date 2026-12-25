# crystal.nvim

Crystal language support for Neovim.

## Features

- **Linting**: Ameba via [nvim-lint](https://github.com/mfussenegger/nvim-lint)
- **Formatting**: `crystal tool format` via [conform.nvim](https://github.com/stevearc/conform.nvim)
- **Treesitter**: Crystal parser from [crystal-lang-tools/tree-sitter-crystal](https://github.com/crystal-lang-tools/tree-sitter-crystal)
- **Endwise**: Auto-insert `end` keywords via [nvim-treesitter-endwise](https://github.com/RRethy/nvim-treesitter-endwise) with Crystal-specific queries
- **Definitions**: `gd` for declarations and `gD` for implementations, without an LSP client
- **Filetypes**: `crystal` and `.cr` files

## Installation

### Setup

Call `setup()` from your plugin manager configuration. crystal.nvim does nothing until you call it.

```lua
-- lua/plugins/crystal.lua
return {
  "LolsonX/crystal.nvim",
  dependencies = {
    "mfussenegger/nvim-lint",
    "stevearc/conform.nvim",
    "nvim-treesitter/nvim-treesitter",
    "RRethy/nvim-treesitter-endwise",
  },
  config = function()
    require("crystal-nvim").setup()
  end,
}
```

Disable integrations you do not use:

```lua
require("crystal-nvim").setup({
  lint = false,
  format = false,
  treesitter = true,
  definitions = true,
})
```

Standard-library navigation is enabled by default. Disable it when needed:

```lua
require("crystal-nvim").setup({
  definitions = { stdlib = false },
})
```

Configure or disable buffer-local navigation mappings:

```lua
require("crystal-nvim").setup({
  definitions = {
    mappings = {
      definition = "gd",
      implementation = "gD", -- Set false to disable.
    },
  },
})
```

Run `:checkhealth crystal-nvim` to verify Crystal, the Tree-sitter parser, optional integrations, and `gd` in an open Crystal buffer.

Benchmark cold and cached definitions lookups with:

```bash
nvim --headless -u tests/minimal_init.lua -l bench/definitions.lua
```

### Definitions

`gd` jumps to Crystal declarations without an LSP client. It searches the project under the nearest `shard.yml` (falling back to `.git`), shards installed in `lib/`, and, unless `definitions.stdlib = false`, the installed Crystal standard library.

- It indexes classes, modules, structs, enums, libs, unions, annotations, aliases, constants, methods, macros and `fun` declarations. Local variables and method arguments resolve to their nearest declaration.
- Instance methods resolve when the receiver's type is known from `Type.new` or a generic, nilable or union type declaration. Private methods are hidden outside their owning type and protected methods outside its hierarchy; ambiguous matches show `pub`, `pro` or `pri`.
- `gD` finds an unqualified method's implementation in the enclosing class, its superclasses and included or extended modules.
- With several matches, both open a picker that lists project results first, then shards, then the standard library.
- Jumps are recorded in the jumplist and tag stack, so `<C-o>` and `<C-t>` return to where you started.
- Lookups follow `require` chains: relative paths, `src/` paths, bare shard names, `shard/path`, `*` and `**` wildcards, and `foo/foo.cr` for `require "foo"`. Shards resolve through `shard.yml` and `shard.lock`. Files without a resolvable require fall back to the whole project.
- LibC navigation picks the host's glibc, musl or operating-system target.

Indexes include unsaved buffers, build in the background when a Crystal buffer opens, and persist under Neovim's cache directory. Large changed projects show indexing notifications. The plugin never compiles the project or writes project files.

Commands:

- `:CrystalDefinitionsRequires` reports missing relative, project and shard sources and undeclared shards as warning signs and in the quickfix list.
- `:CrystalDefinitionsClearCache` clears persisted and in-memory caches.

### Navigation demo

[`demo/navigation`](demo/navigation) is a self-contained Crystal project for manually testing current `gd` behavior and documented future navigation cases.

### Linting, formatting and Tree-sitter

The plugin registers integrations only. Configure nvim-lint to run linting and Conform to format on your preferred events or mappings. Ameba runs from the project's `bin/ameba` when present, otherwise from `PATH`.

After setup, update nvim-treesitter and install the Crystal parser:

```vim
:TSUpdate
:TSInstall crystal
```

## Dependencies

| Plugin | Purpose |
|---|---|
| [nvim-treesitter](https://github.com/nvim-treesitter/nvim-treesitter) | Crystal parser installation |
| [nvim-treesitter-endwise](https://github.com/RRethy/nvim-treesitter-endwise) | Auto-close `end` blocks |
| [nvim-lint](https://github.com/mfussenegger/nvim-lint) | Ameba linter integration |
| [conform.nvim](https://github.com/stevearc/conform.nvim) | `crystal tool format` formatter |

## Structure

```
lua/crystal-nvim/
├── init.lua          -- setup() and option validation
├── definitions.lua   -- public definitions API and setup
├── definitions/
│   ├── paths.lua      -- project roots and source discovery
│   ├── parser.lua     -- Tree-sitter symbol index
│   ├── cache.lua      -- project and disk caches, background indexing
│   ├── stdlib.lua     -- standard library index
│   ├── requires.lua   -- require resolution and diagnostics
│   ├── lookup.lua     -- symbol lookup under the cursor
│   └── navigation.lua -- jumps, picker and mappings
├── health.lua        -- :checkhealth crystal-nvim
├── platform.lua      -- LibC target detection
├── treesitter.lua    -- Crystal parser registration
└── linters/ameba.lua -- Ameba linter for nvim-lint
queries/crystal/endwise.scm -- Endwise queries
```

## Tests

```bash
tests/run.sh
```

Specs need [plenary.nvim](https://github.com/nvim-lua/plenary.nvim) under `$DEPS_DIR` (default `~/.local/share/nvim/lazy`) and the Crystal parser in `~/.local/share/nvim/site/parser`.

## Manual integration (if needed)

If you prefer to manage integrations explicitly, you can also add these configs manually:

**Linting**:
```lua
-- Add to your lint.linters_by_ft.crystal
lint.linters_by_ft.crystal = lint.linters_by_ft.crystal or {}
table.insert(lint.linters_by_ft.crystal, "ameba")
```

**Formatting**:
```lua
-- Add to your conform.formatters_by_ft.crystal
conform.formatters_by_ft.crystal = conform.formatters_by_ft.crystal or {}
table.insert(conform.formatters_by_ft.crystal, "crystal")
```

**Treesitter**: Neovim maps the `crystal` filetype to the `crystal` parser, so no language registration is needed.

Queries from `queries/crystal/endwise.scm` are automatically discovered through Neovim's runtimepath.
