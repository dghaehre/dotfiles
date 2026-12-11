-- Custom functions (converted from init.vim)

local keymap = vim.keymap.set

-- Capture wiki function
local function capture_wiki(is_work)
  local header = vim.fn.input("Header: ", "")
  if header == "" then
    return
  end
  local filename = string.gsub(header, "%s+", "-") .. ".md"
  if is_work then
    filename = "/Users/dghaehre/wikis/work/Inbox/" .. filename
  else
    filename = "/Users/dghaehre/wikis/vimwiki/Inbox/" .. filename
  end
  local out = io.open(filename, "w+")
  if out then
    local t = vim.api.nvim_call_function("strftime", { "%d/%m/%y %H:%M" })
    out:write("# " .. header .. "\n")
    out:write("captured: " .. t .. "\n")
    out:close()
  end
  vim.api.nvim_command("e " .. filename)
end

local function capture_wiki_vimwiki()
  capture_wiki(false)
end

local function capture_wiki_work()
  capture_wiki(true)
end

keymap("n", "<leader>ca", capture_wiki_vimwiki)
keymap("n", "<leader>cja", capture_wiki_work)

keymap("n", "<leader>gy", function()
  require("github_link").copy()
end, { desc = "Copy GitHub link to current line" })

-- Open PR from branch
local function open_pr()
  vim.fn.system("gh pr view --web")
end

keymap("n", "<leader>Po", open_pr)

local function create_pr()
  vim.fn.system("gh pr create --web")
end

keymap("n", "<leader>Pc", create_pr)

-- Open last downloaded file
local function open_last_downloaded_file()
  local last_downloaded = vim.fn.system("ls -t ~/Downloads | head -n 1 | tr -d '\\n'")
  vim.api.nvim_command("e ~/Downloads/" .. last_downloaded)
end

keymap("n", "<leader>od", open_last_downloaded_file)

-- Open todo file
local function open_todo_file()
  local line = vim.api.nvim_get_current_line()
  local last_word = line:match(".*%s(%S+)$")
  if last_word then
    -- Check if it looks like a keyword surrounded by colons (e.g., :keyword:)
    if not last_word:match("^:.*:$") then
      print("Did not find a trailing keyword")
      return
    end
    -- Remove the surrounding colons
    last_word = last_word:gsub(":", "")
    vim.api.nvim_command("e ~/wikis/work/todos/" .. last_word .. ".md")
  end
end

keymap("n", "<leader>ot", open_todo_file)

-- Judge function
local function judge()
  local filename = vim.fn.expand("%:p")
  if filename == "" then
    return
  end
  local buffer = vim.api.nvim_get_current_buf()
  if vim.bo[buffer].modified then
    vim.notify("Save the buffer before running Judge", vim.log.levels.WARN)
    return
  end

  local venv = vim.fs.find(function(name, path)
    return (name == ".venv" or name == "venv") and vim.fn.executable(path .. "/" .. name .. "/bin/judge") == 1
  end, {
    path = vim.fs.dirname(filename),
    upward = true,
  })[1]

  local env = { NO_COLOR = "1" }
  if venv then
    env.VIRTUAL_ENV = venv
    env.PATH = venv .. "/bin:" .. vim.env.PATH
  end

  local line = vim.api.nvim_win_get_cursor(0)[1]
  local column = vim.fn.col("$") - 1
  local target = string.format("%s:%d:%d", filename, line, column)
  local changedtick = vim.api.nvim_buf_get_changedtick(buffer)
  local result = vim.system({ "/usr/bin/env", "judge", "-a", target }, { env = env }):wait()
  vim.cmd("checktime " .. buffer)

  -- Judge returns 1 when an expectation fails, even after applying its correction.
  if result.code == 1 and vim.api.nvim_buf_get_changedtick(buffer) ~= changedtick then
    vim.notify("Judge applied corrections")
  elseif result.code ~= 0 then
    local message = vim.trim(result.stderr or "")
    vim.notify("judge failed: " .. (message ~= "" and message or "exit code " .. result.code), vim.log.levels.ERROR)
  end
end

keymap("n", "<leader>le", judge)

-- Create wikilink function
local function create_wikilink()
  local header = vim.fn.trim(vim.fn.substitute(table.concat(vim.fn.getline(1, 1), ""), "#*", "", ""))
  local list = vim.fn.split(vim.fn.expand("%:p"), "/")
  local path = table.concat({ unpack(list, 5) }, "/")
  return "[" .. header .. "](/" .. path .. ")"
end

keymap("n", "<leader>wy", function()
  vim.fn.setreg('"', create_wikilink())
end)

-- Diff function
function _G.Diff(spec)
  vim.cmd("vertical new")
  vim.cmd("setlocal bufhidden=wipe buftype=nofile nobuflisted noswapfile")
  local cmd = "++edit #"
  if spec and #spec > 0 then
    local git_dir = vim.fn.fnamemodify(vim.fn.finddir(".git", ".;"), ":p:h:h")
    cmd = "!git -C " .. vim.fn.shellescape(git_dir) .. " show " .. spec .. ":#"
  end
  vim.cmd("read " .. cmd)
  vim.cmd("silent 0d_")
  vim.cmd("diffthis")
  vim.cmd("wincmd p")
  vim.cmd("diffthis")
end

vim.api.nvim_create_user_command("Diff", function(opts)
  _G.Diff(opts.args)
end, { nargs = "?" })
