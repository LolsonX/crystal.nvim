return {
  {
    "LolsonX/crystal.nvim",
    main = "crystal-nvim",
    ft = "crystal",
    cmd = { "CrystalDefinitionsRequires", "CrystalDefinitionsClearCache" },
    dependencies = { "RRethy/nvim-treesitter-endwise" },
    opts = {},
  },
  {
    "nvim-treesitter/nvim-treesitter",
    optional = true,
    opts = { ensure_installed = { "crystal" } },
  },
}
