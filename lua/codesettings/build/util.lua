---@class CodesettingsBuildUtil
local M = {}

---@type string
local _root_dir

---Get path relative to git repo root
---@param str string? relative path
---@return string absolute path
function M.path(str)
  if not _root_dir then
    _root_dir = vim.fn.system('git rev-parse --show-toplevel'):gsub('\n', '')
    -- git based detection doesn't work in flake checks (e.g. in CI)
    if (_root_dir or '') == '' or vim.v.shell_error ~= 0 then
      _root_dir = assert(vim.uv.cwd())
    end
  end
  return _root_dir .. '/' .. (str or '')
end

---Get schema file path for an LSP server
---@param lsp_name string
---@return string
function M.schema_path(lsp_name)
  return M.path('after/codesettings-schemas/' .. lsp_name .. '.json')
end

---Get NLS file path for an LSP server
---@param lsp_name string
---@return string
function M.nls_path(lsp_name)
  return M.path('after/codesettings-nls/' .. lsp_name .. '.nls.json')
end

---@class CodesettingsSchemaFile
---@field name string the name of the LSP server
---@field schema_url string url of the package.json of the LSP server
---@field nls_url string|nil url of the NLS JSON file for the LSP server
---@field schema_path string file of the settings json schema of the LSP server

---@return table<string, CodesettingsSchemaFile>
function M.get_schemas()
  local index = require('codesettings.build.schemas').index
  ---@type table<string, CodesettingsSchemaFile>
  local ret = {}
  for server, entry in pairs(index) do
    local package_url = type(entry) == 'table' and entry.schema or entry --[[@as string]]
    local nls = type(entry) == 'table' and entry.nls or nil
    ret[server] = {
      name = server,
      schema_url = package_url,
      nls_url = nls,
      schema_path = M.schema_path(server),
    }
  end
  return ret
end

---Write all contents to file
---@param file string file path to write to
---@param data string data to write
function M.write_file(file, data)
  local fd = io.open(file, 'w+')
  if not fd then
    error(('Could not open file %s for writing'):format(file))
  end
  fd:write(data)
  fd:close()
end

---Delete the given file
---@param f string file path to delete
function M.delete_file(f)
  vim.uv.fs_unlink(f)
end

---Fetch URL content, retrying transient failures such as HTTP 429 rate limiting.
---@param url string
---@param opts? { attempts?: integer, timeout?: integer } attempts defaults to 5, timeout (seconds) defaults to 30
---@return string
function M.fetch(url, opts)
  opts = opts or {}
  local max_attempts = opts.attempts or 5
  local timeout = opts.timeout or 30
  local err = 'empty response'
  local attempt = 0

  while attempt < max_attempts do
    attempt = attempt + 1
    local res = vim
      .system({
        'curl',
        '-fsSL',
        '--compressed',
        '--max-time',
        tostring(timeout),
        '--user-agent',
        'codesettings.nvim-build',
        url,
      }, { text = true })
      :wait()

    if res.code == 0 and res.stdout ~= '' then
      return res.stdout
    end

    err = vim.trim(res.stderr or '')
    if err == '' then
      err = 'empty response'
    end

    -- Only retry transient failures; a 404 means the URL needs fixing by hand.
    local status = tonumber(err:match('returned error: (%d+)'))
    local retryable = status == nil or status == 429 or status >= 500

    if attempt < max_attempts and retryable then
      -- exponential backoff: 2s, 4s, 8s, 16s
      vim.uv.sleep(2 ^ attempt * 1000)
    else
      break
    end
  end

  error(('Failed to fetch %s after %d attempt(s): %s'):format(url, attempt, err))
end

---Convert a TOML string to a Lua table using remarshal;
---requires `remarshal` to be installed and available in PATH
---@param toml string TOML content
---@return table
function M.toml_to_table(toml)
  local tmp = os.tmpname()
  M.write_file(tmp, toml)
  local fd = io.popen('remarshal -if toml -of json < ' .. tmp)
  if not fd then
    os.remove(tmp)
    error('Could not run remarshal (is it installed?)')
  end
  local json = fd:read('*a')
  fd:close()
  os.remove(tmp)
  if json == '' then
    error('remarshal produced no output')
  end
  return vim.json.decode(json)
end

---Format JSON using jq;
---requires `jq` to be installed and available in PATH
---@param obj table
---@return string formatted json string
function M.json_format(obj)
  local tmp = os.tmpname()
  M.write_file(tmp, vim.json.encode(obj))
  local fd = io.popen('jq -S < ' .. tmp)
  if not fd then
    error('Could not format json')
  end
  local ret = fd:read('*a')
  if ret == '' then
    error('Could not format json')
  end
  fd:close()
  return ret
end

return M
