local fn = vim.fn
local api = vim.api

local action_state = require("telescope.actions.state")
local action_set = require("telescope.actions.set")
local actions = require("telescope.actions")
local finders = require("telescope.finders")
local make_entry = require("telescope.make_entry")
local pickers = require("telescope.pickers")
local previewers = require("telescope.previewers")
local sorters = require("telescope.sorters")
local utils = require("telescope.utils")
local conf = require("telescope.config").values

local flatten = utils.flatten

local files = {}

---@param s string
---@return string
local escape_chars = function(s)
  return (s:gsub("[%(%)\\%[%]%-{}%?%+%*%^%$%.|]", "\\%0"))
end

local has_rg_program = function(picker_name, program)
  if fn.executable(program) == 1 then
    return true
  end

  utils.notify(picker_name, {
    msg = string.format(
      "'ripgrep', or similar alternative, is a required dependency for the %s picker. "
        .. "Visit https://github.com/BurntSushi/ripgrep#installation for installation instructions.",
      picker_name
    ),
    level = "ERROR",
  })
  return false
end

local get_open_filelist = function(grep_open_files, cwd)
  if not grep_open_files then
    return nil
  end

  local bufnrs = vim.tbl_filter(function(b)
    if not vim.bo[b].buflisted then
      return false
    end
    return true
  end, api.nvim_list_bufs())
  if not next(bufnrs) then
    return
  end

  local filelist = {}
  for _, bufnr in ipairs(bufnrs) do
    local file = api.nvim_buf_get_name(bufnr)
    table.insert(filelist, utils.make_relative(file, cwd))
  end
  return filelist
end

-- A copy of `opts.additional_args` (a list or a function returning one): the pickers append to it.
local get_additional_args = function(opts)
  local args = opts.additional_args
  if type(args) == "function" then
    args = args(opts)
  end
  return type(args) == "table" and vim.list_extend({}, args) or {}
end

local warn_unavailable = function(key, command)
  utils.notify("builtin.find_files", {
    msg = ("The `%s` key is not available for the `%s` command."):format(key, command),
    level = "WARN",
  })
end

local opts_contain_invert = function(args)
  local invert = false
  local files_with_matches = false

  for _, v in ipairs(args) do
    if v == "--invert-match" then
      invert = true
    elseif v == "--files-with-matches" or v == "--files-without-match" then
      files_with_matches = true
    end

    if #v >= 2 and v:sub(1, 1) == "-" and v:sub(2, 2) ~= "-" then
      local non_option = false
      for i = 2, #v do
        local vi = v:sub(i, i)
        if vi == "=" then -- ignore option -g=xxx
          break
        elseif vi == "g" or vi == "f" or vi == "m" or vi == "e" or vi == "r" or vi == "t" or vi == "T" then
          non_option = true
        elseif non_option == false and vi == "v" then
          invert = true
        elseif non_option == false and vi == "l" then
          files_with_matches = true
        end
      end
    end
  end
  return invert, files_with_matches
end

-- Special keys:
--  opts.search_dirs -- list of directory to search in
--  opts.grep_open_files -- boolean to restrict search to open files
---@param opts telescope.builtin.live_grep.opts
files.live_grep = function(opts)
  local vimgrep_arguments = opts.vimgrep_arguments or conf.vimgrep_arguments
  if not has_rg_program("live_grep", vimgrep_arguments[1]) then
    return
  end
  local search_dirs = opts.search_dirs
  local grep_open_files = opts.grep_open_files
  opts.cwd = opts.cwd and utils.path_expand(opts.cwd) or vim.uv.cwd()

  local filelist = get_open_filelist(grep_open_files, opts.cwd)
  if search_dirs then
    for i, path in ipairs(search_dirs) do
      search_dirs[i] = utils.path_expand(path)
    end
  end

  local additional_args = get_additional_args(opts)

  if opts.type_filter then
    additional_args[#additional_args + 1] = "--type=" .. opts.type_filter
  end

  if type(opts.glob_pattern) == "string" then
    additional_args[#additional_args + 1] = "--glob=" .. opts.glob_pattern
  elseif type(opts.glob_pattern) == "table" then
    for i = 1, #opts.glob_pattern do
      additional_args[#additional_args + 1] = "--glob=" .. opts.glob_pattern[i]
    end
  end

  if opts.file_encoding then
    additional_args[#additional_args + 1] = "--encoding=" .. opts.file_encoding
  end

  if opts.hidden then
    additional_args[#additional_args + 1] = "--hidden"
  end

  local args = flatten({ vimgrep_arguments, additional_args })
  opts.__inverted, opts.__matches = opts_contain_invert(args)

  local live_grepper = finders.new_job(function(prompt)
    if not prompt or prompt == "" then
      return nil
    end

    local search_list ---@type string[]? `filelist` is nil without listed buffers

    if grep_open_files then
      search_list = filelist
    elseif search_dirs then
      search_list = search_dirs
    end

    return flatten({ args, "--", prompt, search_list })
  end, opts.entry_maker or make_entry.gen_from_vimgrep(opts), nil, opts.cwd)

  pickers
    .new(opts, {
      prompt_title = "Live Grep",
      finder = live_grepper,
      previewer = conf.grep_previewer(opts),
      -- TODO: It would be cool to use `--json` output for this
      -- and then we could get the highlight positions directly.
      sorter = sorters.highlighter_only(),
      attach_mappings = function(_, map)
        map("i", "<c-space>", actions.to_fuzzy_refine)
        return true
      end,
      push_cursor_on_edit = true,
    })
    :find()
end

---@param opts telescope.builtin.grep_string.opts
files.grep_string = function(opts)
  local vimgrep_arguments = vim.nonnil(opts.vimgrep_arguments, conf.vimgrep_arguments) --[[@as string[] ]]
  if not has_rg_program("grep_string", vimgrep_arguments[1]) then
    return
  end
  local word
  local mode = fn.mode()
  local visual = mode == "v" or mode == "V" or mode == "\22"

  if visual then
    local selection = fn.getregion(fn.getpos("v"), fn.getpos("."), { type = mode })
    word = vim.nonnil(opts.search, table.concat(selection, "\n"))
  else
    -- only expand when needed: errors if the cursor is not on a word
    word = opts.search
    if word == nil then
      word = fn.expand("<cword>")
    end
  end

  word = tostring(word)
  local search = opts.use_regex and word or escape_chars(word)
  local search_args = search == "" and { "-v", "--", "^[[:space:]]*$" } or { "--", search }

  local additional_args = get_additional_args(opts)

  if opts.file_encoding then
    additional_args[#additional_args + 1] = "--encoding=" .. opts.file_encoding
  end

  if opts.hidden then
    additional_args[#additional_args + 1] = "--hidden"
  end

  local args
  if visual == true then
    args = flatten({
      vimgrep_arguments,
      additional_args,
      search_args,
    })
  else
    args = flatten({
      vimgrep_arguments,
      additional_args,
      opts.word_match,
      search_args,
    })
  end

  opts.__inverted, opts.__matches = opts_contain_invert(args)

  if opts.grep_open_files then
    for _, file in ipairs(get_open_filelist(opts.grep_open_files, opts.cwd) or {}) do
      table.insert(args, file)
    end
  elseif opts.search_dirs then
    for _, path in ipairs(opts.search_dirs) do
      table.insert(args, utils.path_expand(path))
    end
  end

  opts.entry_maker = opts.entry_maker or make_entry.gen_from_vimgrep(opts)
  pickers
    .new(opts, {
      prompt_title = "Find Word (" .. word:gsub("\n", "\\n") .. ")",
      finder = finders.new_oneshot_job(args, opts),
      previewer = conf.grep_previewer(opts),
      sorter = conf.generic_sorter(opts),
      push_cursor_on_edit = true,
    })
    :find()
end

---@param opts telescope.builtin.find_files.opts
files.find_files = function(opts)
  ---@type string[]?
  local find_command = (function()
    if opts.find_command then
      if type(opts.find_command) == "function" then
        return opts.find_command(opts)
      end
      return opts.find_command
    elseif 1 == fn.executable("rg") then
      return { "rg", "--files", "--color", "never" }
    elseif 1 == fn.executable("fd") then
      return { "fd", "--type", "f", "--color", "never" }
    elseif 1 == fn.executable("fdfind") then
      return { "fdfind", "--type", "f", "--color", "never" }
    elseif 1 == fn.executable("find") and not utils.iswin then
      return { "find", ".", "-type", "f" }
    elseif 1 == fn.executable("where") then
      return { "where", "/r", ".", "*" }
    end
  end)()

  if not find_command then
    utils.notify("builtin.find_files", {
      msg = "You need to install either find, fd, or rg",
      level = "ERROR",
    })
    return
  end

  local command = find_command[1]
  local hidden = opts.hidden
  local no_ignore = opts.no_ignore
  local no_ignore_parent = opts.no_ignore_parent
  local follow = opts.follow
  local search_dirs = opts.search_dirs
  local search_file = opts.search_file

  if search_dirs then
    for k, v in pairs(search_dirs) do
      search_dirs[k] = utils.path_expand(v)
    end
  end

  if command == "fd" or command == "fdfind" or command == "rg" then
    if hidden then
      find_command[#find_command + 1] = "--hidden"
    end
    if no_ignore then
      find_command[#find_command + 1] = "--no-ignore"
    end
    if no_ignore_parent then
      find_command[#find_command + 1] = "--no-ignore-parent"
    end
    if follow then
      find_command[#find_command + 1] = "-L"
    end
    if search_file then
      if command == "rg" then
        find_command[#find_command + 1] = "-g"
        find_command[#find_command + 1] = "*" .. search_file .. "*"
      else
        find_command[#find_command + 1] = search_file
      end
    end
    if search_dirs then
      if command ~= "rg" and not search_file then
        find_command[#find_command + 1] = "."
      end
      vim.list_extend(find_command, search_dirs)
    end
  elseif command == "find" then
    if not hidden then
      table.insert(find_command, { "-not", "-path", "*/.*" })
      find_command = flatten(find_command)
    end
    if no_ignore ~= nil then
      warn_unavailable("no_ignore", "find")
    end
    if no_ignore_parent ~= nil then
      warn_unavailable("no_ignore_parent", "find")
    end
    if follow then
      table.insert(find_command, 2, "-L")
    end
    if search_file then
      table.insert(find_command, "-name")
      table.insert(find_command, "*" .. search_file .. "*")
    end
    if search_dirs then
      table.remove(find_command, 2)
      for _, v in pairs(search_dirs) do
        table.insert(find_command, 2, v)
      end
    end
  elseif command == "where" then
    if hidden ~= nil then
      warn_unavailable("hidden", "where")
    end
    if no_ignore ~= nil then
      warn_unavailable("no_ignore", "where")
    end
    if no_ignore_parent ~= nil then
      warn_unavailable("no_ignore_parent", "where")
    end
    if follow ~= nil then
      warn_unavailable("follow", "where")
    end
    if search_dirs ~= nil then
      warn_unavailable("search_dirs", "where")
    end
    if search_file ~= nil then
      warn_unavailable("search_file", "where")
    end
  end

  if opts.cwd then
    opts.cwd = utils.path_expand(opts.cwd)
  end

  opts.entry_maker = opts.entry_maker or make_entry.gen_from_file(opts)

  pickers
    .new(opts, {
      prompt_title = "Find Files",
      __locations_input = true,
      finder = finders.new_oneshot_job(find_command, opts),
      previewer = conf.grep_previewer(opts),
      sorter = conf.file_sorter(opts),
    })
    :find()
end

---@param opts telescope.builtin.treesitter.opts
files.treesitter = function(opts)
  opts.show_line = vim.nonnil(opts.show_line, true)
  local ts = vim.treesitter
  local bufnr = opts.bufnr --[[@as integer]] -- set by `apply_config`
  local ft = vim.bo[bufnr].filetype
  local lang = ts.language.get_lang(ft)

  if not (lang and ts.language.add(lang)) then
    utils.notify("builtin.treesitter", {
      msg = "No parser for the current buffer",
      level = "ERROR",
    })
    return
  end
  local query = ts.query.get(lang, "locals")
  if not query then
    utils.notify("builtin.treesitter", {
      msg = "No locals query for the current buffer",
      level = "ERROR",
    })
    return
  end

  local parser = assert(ts.get_parser(bufnr))
  parser:parse()
  local root = parser:trees()[1]:root()

  local results = {}
  for id, node, _ in query:iter_captures(root, bufnr) do
    local kind = query.captures[id]

    if node and kind and vim.startswith(kind, "local.definition") then
      table.insert(results, { kind = kind:gsub("^local%.definition", ""):gsub("^%.", ""), node = node })
    end
  end

  results = utils.filter_symbols(results, opts)
  if vim.tbl_isempty(results) then
    -- error message already printed in `utils.filter_symbols` (if any)
    return
  end

  pickers
    .new(opts, {
      prompt_title = "Treesitter Symbols",
      finder = finders.new_table({
        results = results,
        entry_maker = opts.entry_maker or make_entry.gen_from_treesitter(opts),
      }),
      previewer = conf.grep_previewer(opts),
      sorter = conf.prefilter_sorter({
        tag = "kind",
        sorter = conf.generic_sorter(opts),
      }),
      push_cursor_on_edit = true,
    })
    :find()
end

---@param opts telescope.builtin.current_buffer_fuzzy_find.opts
files.current_buffer_fuzzy_find = function(opts)
  -- All actions are on the current buffer
  local filename = api.nvim_buf_get_name(opts.bufnr)
  local filetype = vim.bo[opts.bufnr].filetype

  local lines = api.nvim_buf_get_lines(opts.bufnr, 0, -1, false)
  local lines_with_numbers = {}

  for lnum, line in ipairs(lines) do
    table.insert(lines_with_numbers, {
      lnum = lnum,
      bufnr = opts.bufnr,
      filename = filename,
      text = line,
    })
  end

  local lang = vim.treesitter.language.get_lang(filetype)
  if lang and vim.treesitter.language.add(lang) then
    local parser = vim.treesitter.get_parser(opts.bufnr, lang)
    local query = vim.treesitter.query.get(lang, "highlights")
    if query then
      local root = assert(parser):parse()[1]:root()

      local line_highlights = setmetatable({}, {
        __index = function(t, k)
          local obj = {}
          rawset(t, k, obj)
          return obj
        end,
      })

      for id, node in query:iter_captures(root, opts.bufnr, 0, -1) do
        local hl = "@" .. query.captures[id]
        if hl and type(hl) ~= "number" then
          local row1, col1, row2, col2 = node:range()

          if row1 == row2 then
            local row = row1 + 1

            for index = col1, col2 do
              line_highlights[row][index] = hl
            end
          else
            local row = row1 + 1
            for index = col1, #lines[row] do
              line_highlights[row][index] = hl
            end

            while row < row2 + 1 do
              row = row + 1

              for index = 0, #(lines[row] or {}) do
                line_highlights[row][index] = hl
              end
            end
          end
        end
      end

      opts.line_highlights = line_highlights
    end
  end

  pickers
    .new(opts, {
      prompt_title = "Current Buffer Fuzzy",
      finder = finders.new_table({
        results = lines_with_numbers,
        entry_maker = opts.entry_maker or make_entry.gen_from_buffer_lines(opts),
      }),
      sorter = conf.generic_sorter(opts),
      previewer = conf.grep_previewer(opts),
      attach_mappings = function()
        actions.select_default:replace(function(prompt_bufnr)
          local selection = action_state.get_selected_entry()
          if not selection then
            utils.__warn_no_selection("builtin.current_buffer_fuzzy_find")
            return
          end
          local current_picker = action_state.get_current_picker(prompt_bufnr)
          local searched_for = action_state.get_current_line()

          local sorter = current_picker.sorter
          ---@type telescope.Highlights
          local sorter_highlights = sorter.highlighter and sorter:highlighter(searched_for, selection.ordinal) or {}
          local highlights = vim.tbl_map(function(hl)
            if type(hl) == "table" and hl.start then
              return hl.start
            elseif type(hl) == "number" then
              return hl
            end
            error("Invalid higlighter fn")
          end, sorter_highlights)

          local first_col = 0
          if #highlights > 0 then
            first_col = math.min(unpack(highlights) --[[@as integer]]) --[[@as integer]] - 1
          end

          actions.close(prompt_bufnr)
          vim.schedule(function()
            vim.cmd.normal({ "m'", bang = true })
            api.nvim_win_set_cursor(0, { selection.lnum, first_col })
          end)
        end)

        return true
      end,
    })
    :find()
end

---@param opts telescope.builtin.tags.opts
files.tags = function(opts)
  local tagfiles = opts.ctags_file and { opts.ctags_file } or fn.tagfiles()
  for i, ctags_file in ipairs(tagfiles) do
    tagfiles[i] = fn.expand(ctags_file, true)
  end
  if vim.tbl_isempty(tagfiles) then
    utils.notify("builtin.tags", {
      msg = "No tags file found. Create one with ctags -R",
      level = "ERROR",
    })
    return
  end
  -- with 'tagrelative', relative file names are relative to the directory of their tags file; the files are
  -- read with one `cat`, so this is only possible if they are all in the same directory
  local tags_dir
  if vim.o.tagrelative then
    for _, ctags_file in ipairs(tagfiles) do
      local dir = vim.fs.normalize(vim.fs.dirname(vim.fs.abspath(ctags_file)))
      if tags_dir and dir ~= tags_dir then
        tags_dir = nil
        break
      end
      tags_dir = dir
    end
    if tags_dir == vim.fs.normalize(vim.uv.cwd() or "") then
      tags_dir = nil
    end
  end
  opts.entry_maker = vim.nonnil(opts.entry_maker, make_entry.gen_from_ctags(opts, tags_dir))

  pickers
    .new(opts, {
      prompt_title = "Tags",
      finder = finders.new_oneshot_job(flatten({ "cat", tagfiles }), opts),
      previewer = previewers.ctags.new(opts),
      sorter = conf.generic_sorter(opts),
      attach_mappings = function()
        action_set.select:enhance({
          post = function()
            local selection = action_state.get_selected_entry()
            if not selection then
              return
            end

            if selection.scode then
              -- un-escape / then escape required
              -- special chars for fn.search()
              -- ] ~ *
              local scode = selection.scode:gsub([[\/]], "/"):gsub("[%]~*]", function(x)
                return "\\" .. x
              end)

              vim.cmd.normal({ "gg", bang = true, mods = { keepjumps = true } })
              fn.search(scode)
              vim.cmd.normal({ "zz", bang = true })
            else
              api.nvim_win_set_cursor(0, { selection.lnum, 0 })
            end
          end,
        })
        return true
      end,
    })
    :find()
end

---@param opts telescope.builtin.current_buffer_tags.opts
files.current_buffer_tags = function(opts)
  return files.tags(vim.tbl_extend("force", {
    prompt_title = "Current Buffer Tags",
    only_current_file = true,
    path_display = "hidden",
  }, opts) --[[@as telescope.builtin.tags.opts]])
end

local function apply_checks(mod)
  for k, v in pairs(mod) do
    mod[k] = function(opts)
      opts = opts or {}

      v(opts)
    end
  end

  return mod
end

return apply_checks(files)
