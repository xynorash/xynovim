-- A Mason registry put in front of the pinned upstream one (lua/plugins/mason-pin.lua), on Windows only:
-- index of package name -> module with its spec. Keep it to what upstream cannot give.
return {
  ["bacon-ls"] = "xynovim.mason_registry.bacon_ls",
}
