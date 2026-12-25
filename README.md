# crystal.nvim

Crystal language support for Neovim.

## Features

- **Linting**: Ameba via [nvim-lint](https://github.com/mfussenegger/nvim-lint)
- **Formatting**: `crystal tool format` via [conform.nvim](https://github.com/stevearc/conform.nvim)
- **Treesitter**: Crystal parser from [crystal-lang-tools/tree-sitter-crystal](https://github.com/crystal-lang-tools/tree-sitter-crystal)
- **Endwise**: Auto-insert `end` keywords via [nvim-treesitter-endwise](https://github.com/RRethy/nvim-treesitter-endwise) with Crystal-specific queries
- **Definitions**: `gd` for declarations and `gD` (`gI` under LazyVim) for implementations, without an LSP client
- **Tags**: `<C-]>`, `:tag` and `:tjump` use the same lookup through `tagfunc`
- **Filetypes**: `crystal` and `.cr` files

## Installation

### lazy.nvim and LazyVim

The plugin ships a `lazy.lua` spec, so one line is enough:

```lua
-- lua/plugins/crystal.lua
return { "LolsonX/crystal.nvim" }
```

It loads on the `crystal` filetype, calls `setup()` with `opts`, installs nvim-treesitter-endwise and adds `crystal` to nvim-treesitter's `ensure_installed`. Pass options through `opts`:

```lua
return { "LolsonX/crystal.nvim", opts = { definitions = { stdlib = false } } }
```

Under LazyVim the implementation mapping defaults to `gI`, matching LazyVim's LSP keys, and `gD` stays LazyVim's declaration key. LazyVim maps `gI` and `gD` to LSP calls whenever any server attaches, even one without Crystal support. crystal.nvim takes back its keys when no attached server supports the method, and leaves them to a server that does.

### Other plugin managers

Call `setup()` yourself. crystal.nvim does nothing until you call it.

```lua
require("crystal-nvim").setup()
```

Full documentation: `:h crystal-nvim`.

Defaults:

```lua
require("crystal-nvim").setup({
  lint = "auto",
  format = "auto",
  treesitter = true,
  definitions = {
    stdlib = true,
    tagfunc = true,
    cache_dir = nil,
    mappings = {
      definition = "gd",
      implementation = "gD",
    },
  },
})
```

`lint` and `format` default to `"auto"`: each is enabled when nvim-lint or conform.nvim is installed and skipped silently when not. `true` warns when the plugin is missing; `false` disables it. Set `definitions = false` to disable navigation.

Standard-library navigation is enabled by default. Disable it when needed:

```lua
require("crystal-nvim").setup({
  definitions = { stdlib = false },
})
```

Store definition caches in another directory (`~` is expanded):

```lua
require("crystal-nvim").setup({
  definitions = { cache_dir = "~/.cache/crystal-defs" },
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

A key the buffer already maps, such as an LSP `gd`, is kept, with a debug message naming the option to change. Map your own keys to the `<Plug>` mappings instead:

```lua
vim.keymap.set("n", "<leader>cd", "<Plug>(crystal-definition)")
vim.keymap.set("n", "<leader>ci", "<Plug>(crystal-implementation)")
```

Crystal buffers also get a buffer-local `tagfunc`, unless one is already set, so `<C-]>`, `CTRL-W ]`, `:tag Widget`, `:tag App::Widget` and `:tjump` use the definitions lookup. Regular-expression tag searches fall back to `tags` files. Disable with `definitions = { tagfunc = false }`.

Run `:checkhealth crystal-nvim` to verify Crystal, the Tree-sitter parser, nvim-lint and the Ameba executable it would use, conform.nvim, nvim-treesitter-endwise, the definitions cache directory and standard library path, and the configured mappings in an open Crystal buffer, including keys another mapping owns.

Benchmark cold and cached definitions lookups with:

```bash
nvim --headless -u tests/minimal_init.lua -l bench/definitions.lua
```

### Definitions

`gd` jumps to Crystal declarations without an LSP client. It searches the project under the nearest `shard.yml` (falling back to `.git`), shards installed in `lib/`, and, unless `definitions.stdlib = false`, the installed Crystal standard library.

- It indexes classes, modules, structs, enums, libs, unions, annotations, aliases, constants, methods, macros and `fun` declarations. Local variables and method arguments resolve to their nearest declaration.
- Instance methods resolve when the receiver's type can be inferred lexically: `Type.new`, literals, type declarations and restrictions, declared return types (`def owner : Owner`), instance variables, `getter`/`property` declarations, locals assigned from those, and chains such as `Box.new.owner.greet`. Lookups walk superclasses and included modules. Private methods are hidden outside their owning type and protected methods outside its hierarchy; ambiguous matches show `pub`, `pro` or `pri`.
- `gD` finds an unqualified method's implementation in the enclosing class, its superclasses and included or extended modules.
- With several matches, both open a picker that lists project results first, then shards, then the standard library.
- Jumps are recorded in the jumplist and tag stack, so `<C-o>` and `<C-t>` return to where you started.
- When nothing is found, the message says why: no symbol under the cursor, no declaration for the symbol, the project index still building, or a missing Crystal parser.
- Lookups follow `require` chains: relative paths, `src/` paths, bare shard names, `shard/path`, `*` and `**` wildcards, and `foo/foo.cr` for `require "foo"`. Shards resolve through `shard.yml` and `shard.lock`. Files without a resolvable require fall back to the whole project.
- LibC navigation picks the host's glibc, musl or operating-system target.

Indexes include unsaved buffers, build in the background when a Crystal buffer opens, and persist under `definitions.cache_dir`, else `vim.g.crystal_nvim_cache_dir`, else Neovim's cache directory. Large changed projects show indexing notifications. The plugin never compiles the project or writes project files.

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
│   ├── navigation.lua -- jumps, picker and mappings
│   └── tags.lua       -- tagfunc for Crystal buffers
├── health.lua        -- :checkhealth crystal-nvim
├── platform.lua      -- LibC target detection
├── treesitter.lua    -- Crystal parser registration
└── linters/ameba.lua -- Ameba linter for nvim-lint
queries/crystal/endwise.scm -- Endwise queries
doc/crystal-nvim.txt        -- :h crystal-nvim
```

## Development

Tasks run through [just](https://github.com/casey/just); each recipe wraps a script you can also run directly.

| Command | Does |
|---|---|
| `just deps` | `scripts/deps.sh`: clones plenary.nvim and builds the Crystal parser at the revision pinned in `scripts/tree-sitter-crystal.rev` |
| `just test` | `tests/run.sh`: setup smoke test, then every `tests/*_spec.lua` in its own Neovim |
| `just test tests/ameba_spec.lua` | runs only the given spec files |
| `just lint` | `stylua --check .` and `selene .` |
| `just fmt` | formats with stylua |
| `just bench [files]` | `scripts/bench.sh`: definitions benchmark over a generated require graph (default 200 files) |
| `just check` | lint, then tests |
| `just helptags` | regenerates `doc/tags` |

Tests never touch your own Neovim setup. Dependencies live in `.tests/` (ignored by git; override with `DEPS_DIR`), and `tests/run.sh` points `XDG_CONFIG_HOME`, `XDG_DATA_HOME`, `XDG_STATE_HOME` and `XDG_CACHE_HOME` into `.tests/xdg/`. The parser is built with `cc` (or `gcc` on Linux) into `.tests/site/parser` and rebuilt when the pinned revision changes. `tests/run.sh` bootstraps dependencies first; set `SKIP_DEPS=1` to skip that when working offline.

Set `CRYSTAL_NVIM_BENCH_ROOT` to a Crystal project to also run the prewarm benchmark.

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
