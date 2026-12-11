local M = {}
local busy = false
local cache = {}

function M.clear_cache()
  cache = {}
end

local function encode(value)
  return (value:gsub("[^%w%-._~]", function(char)
    return string.format("%%%02X", char:byte())
  end))
end

function M.copy()
  if busy then
    vim.notify("GitHub link lookup is already running", vim.log.levels.INFO)
    return
  end
  local buf = vim.api.nvim_get_current_buf()
  local file = vim.api.nvim_buf_get_name(buf)
  if file == "" or vim.bo[buf].buftype ~= "" then
    vim.notify("GitHub links require a file buffer", vim.log.levels.WARN)
    return
  end
  local line = vim.api.nvim_win_get_cursor(0)[1]
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local tick = vim.api.nvim_buf_get_changedtick(buf)
  local cwd = vim.fs.dirname(file)
  busy = true

  local thread
  local function resume(...)
    local ok, err = coroutine.resume(thread, ...)
    if not ok then
      busy = false
      vim.notify("GitHub link: " .. tostring(err), vim.log.levels.ERROR)
    elseif coroutine.status(thread) == "dead" then
      busy = false
    end
  end

  thread = coroutine.create(function()
    -- Argument lists avoid shell quoting issues; use the file's directory even
    -- when Neovim's working directory belongs to another repository.
    local function run(args, optional)
      vim.system(args, { cwd = cwd, text = true, timeout = 15000 }, function(result)
        vim.schedule(function()
          resume(result)
        end)
      end)
      local result = coroutine.yield()
      if result.code ~= 0 and not optional then
        error(vim.trim(result.stderr or "") ~= "" and vim.trim(result.stderr) or (args[1] .. " failed"), 0)
      end
      return result
    end

    local function output(args)
      return vim.trim(run(args).stdout)
    end

    local root = output({ "git", "rev-parse", "--show-toplevel" })
    local function remote(args, optional, context)
      local key = root .. "\0" .. (context or "") .. "\0" .. table.concat(args, "\0")
      local entry = cache[key]
      local now = vim.uv.hrtime() / 1e9
      if entry and now - entry.time < 60 then
        return entry.result
      end
      local result = run(args, optional)
      if result.code == 0 then
        cache[key] = { result = result, time = now }
      end
      return result
    end
    local relative = file:sub(#root + 2)
    if file:sub(1, #root + 1) ~= root .. "/" then
      error("File is outside the repository", 0)
    end
    local head = output({ "git", "rev-parse", "HEAD" })
    local repo = vim.json.decode(remote({ "gh", "repo", "view", "--json", "url,defaultBranchRef" }).stdout)
    if not repo.defaultBranchRef or not repo.defaultBranchRef.name then
      error("Repository has no default branch", 0)
    end
    -- Keep the host so this also works with GitHub Enterprise.
    local repository = assert(repo.url:match("^https?://(.+)$"), "Invalid GitHub repository URL")
    local host, name = repository:match("^([^/]+)/(.+)$")
    local function api(endpoint, optional, raw)
      local args = { "gh", "api", "--hostname", host, "repos/" .. name .. "/" .. endpoint }
      if raw then
        vim.list_extend(args, { "-H", "Accept: application/vnd.github.raw+json" })
      end
      return remote(args, optional)
    end

    -- Only trust remote-tracking refs belonging to the repository gh selected.
    -- This avoids confusing an upstream repository with a fork.
    local remotes = {}
    local config = run({ "git", "config", "--get-regexp", "^remote\\..*\\.url$" }, true)
    for remote_name, remote_url in config.stdout:gmatch("remote%.(.-)%.url ([^\n]+)") do
      remote_url = remote_url:gsub("%.git$", ""):gsub("^https?://", "")
        :gsub("^ssh://", ""):gsub("^[^@/]+@", ""):gsub(":", "/", 1)
      if remote_url == repository then
        table.insert(remotes, "refs/remotes/" .. remote_name .. "/")
      end
    end
    local default_commit
    for _, prefix in ipairs(remotes) do
      local result = run({ "git", "rev-parse", "--verify", prefix .. repo.defaultBranchRef.name }, true)
      if result.code == 0 then
        default_commit = vim.trim(result.stdout)
        break
      end
    end

    local path = relative:gsub("[^/]+", encode)
    local function matches(ref, local_commit, fallback)
      local result
      if local_commit then
        result = run({ "git", "show", local_commit .. ":" .. relative }, true)
        if result.code ~= 0 and not fallback then
          return false
        end
      end
      if not result or result.code ~= 0 then
        result = api("contents/" .. path .. "?ref=" .. encode(ref), true, true)
      end
      if result.code ~= 0 then
        if (result.stderr or ""):match("HTTP 404") then
          return false
        end
        error(vim.trim(result.stderr), 0)
      end
      local content = result.stdout:gsub("^\239\187\191", ""):gsub("\r\n", "\n")
      local published = vim.split(content, "\n", { plain = true })
      if published[#published] == "" and #published > 1 then
        table.remove(published)
      end
      return vim.deep_equal(lines, published)
    end

    local function pr_head()
      local branch = run({ "git", "symbolic-ref", "--quiet", "--short", "HEAD" }, true)
      local prs
      if branch.code == 0 then
        prs = vim.json.decode(remote({
          "gh", "pr", "list", "--repo", repository, "--head", vim.trim(branch.stdout),
          "--state", "open", "--json", "headRefOid", "--limit", "2",
        }, false, head).stdout)
        if #prs > 1 then
          error("Multiple open PRs match this branch; select the repository with gh repo set-default", 0)
        end
      else
        -- Jujutsu and detached Git checkouts have no current branch. GitHub can
        -- still identify an open PR containing the checked-out commit.
        local result = api("commits/" .. head .. "/pulls", true)
        if result.code ~= 0 and not (result.stderr or ""):match("HTTP 422")
          and not (result.stderr or ""):match("HTTP 404") then
          error(vim.trim(result.stderr), 0)
        end
        prs = {}
        if result.code == 0 then
          for _, pr in ipairs(vim.json.decode(result.stdout)) do
            if pr.state == "open" then
              table.insert(prs, { headRefOid = pr.head.sha })
            end
          end
        end
        if #prs > 1 then
          error("Multiple open PRs contain this commit; check out a PR branch first", 0)
        end
      end
      return prs[1] and prs[1].headRefOid
    end

    -- Prefer the main file even on a PR when its published contents match.
    local ref = repo.defaultBranchRef.name
    if not matches(ref, default_commit) then
      local pr = pr_head()
      ref = pr or head
      -- HEAD alone is not proof of publication. Remote-tracking refs can
      -- establish that locally; otherwise validate it through GitHub.
      local published
      if not pr and #remotes > 0 then
        local args = { "git", "for-each-ref", "--contains", head, "--format=%(refname)" }
        vim.list_extend(args, remotes)
        published = output(args) ~= ""
      end
      local local_commit = (pr or published) and ref or nil
      if not matches(ref, local_commit, pr ~= nil) then
        error("Buffer differs from the published file; save and push your changes before copying a line link", 0)
      end
    end
    local url = repo.url .. "/blob/" .. encode(ref) .. "/" .. path .. "?plain=1#L" .. line
    if not vim.api.nvim_buf_is_valid(buf) or vim.api.nvim_buf_get_changedtick(buf) ~= tick
      or vim.api.nvim_buf_get_name(buf) ~= file then
      error("Buffer changed during lookup; try again", 0)
    end
    vim.fn.setreg("+", url)
    vim.notify("Copied: " .. url)
  end)
  resume()
end

return M
