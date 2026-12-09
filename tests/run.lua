-- Offline harness for RaceSaver.lua.
--
-- Stubs the CSP/AC surface the script touches, then drives it against real files
-- on disk in a throwaway directory, so the rename logic can be checked without
-- launching Assetto Corsa.

local SCRIPT = 'RaceSaver.lua'
local ROOT = '/tmp/opencode/racesaver-test'

local carNames = { ks_mazda_mx5_cup = 'Mazda MX5 Cup' }
local trackNames = { vhe_interlagos = 'GP Endurance - Interlagos' }

-- ---------------------------------------------------------------- io extensions

local function fileExists(p)
  local f = io.open(p, 'rb')
  if f then f:close() return true end
  return false
end

local function dirExists(p)
  local h = io.popen('test -d "' .. p .. '" && echo yes')
  local s = h:read('*l'); h:close()
  return s == 'yes'
end

local function statField(p, field)
  local h = io.popen('stat -c %' .. field .. ' "' .. p .. '" 2>/dev/null')
  local s = h:read('*l'); h:close()
  return tonumber(s)
end

local inUse = {}          -- path -> true, to simulate AC still holding a file open
local clickButton = nil   -- button label to report as pressed on the next render
local rendered = {}       -- every text line the window drew, in order

function io.scanDir(dir, mask)
  if not dirExists(dir) then return {} end
  local h = io.popen('ls -1A "' .. dir .. '" 2>/dev/null')
  local out = {}
  for line in h:lines() do out[#out + 1] = line end
  h:close()
  return out
end

function io.fileExists(p) return fileExists(p) end
function io.exists(p) return fileExists(p) or dirExists(p) end
function io.dirExists(p) return dirExists(p) end

function io.fileSize(p)
  local f = io.open(p, 'rb')
  if not f then return -1 end
  local size = f:seek('end')
  f:close()
  return size
end

function io.fileInUse(p) return inUse[p] == true end
function io.lastWriteTime(p) return statField(p, 'Y') or -1 end

function io.move(src, dst, replaceExisting)
  if not replaceExisting and fileExists(dst) then return false end
  return os.rename(src, dst) ~= nil
end

-- ---------------------------------------------------------------- ac / ui stubs

local function resetGlobals(dirs, sim)
  _G.script = {}
  _G.rgb = function(r, g, b) return { r = r, g = g, b = b } end
  _G.rgbm = function(r, g, b, m) return { r = r, g = g, b = b, m = m or 1 } end

  local logs = {}

  _G.ui = setmetatable({}, {
    __index = function() return function() return false end end,
  })

  _G.ui.button = function(label)
    if clickButton and label == clickButton then
      clickButton = nil
      return true
    end
    return false
  end

  -- Captured rather than drawn: the window's text is what the app actually says
  -- to the player, so it is what the tests read.
  local function draw(s) rendered[#rendered + 1] = tostring(s) end
  _G.ui.text = draw
  _G.ui.textColored = draw
  _G.ui.header = draw

  _G.ui.checkbox = function() return false end

  _G.ac = {
    FolderID = { Logs = 7, Replays = 9, ReplaysTemp = 10 },
    storage = function(layout)
      local t = {}
      for k, v in pairs(layout) do t[k] = v end
      return t
    end,
    getSim = function() return sim end,
    getServerName = function() return sim.serverName end,
    getCarID = function() return sim.carId end,
    getTrackID = function() return sim.trackId end,
    getCarNameByID = function(id) return carNames[id] or id end,
    getTrackNameByID = function(id) return trackNames[id] or id end,
    getFolder = function(id)
      if id == 7 then return ROOT .. '/logs' end
      if id == 9 then return dirs.replay end
      if id == 10 then return dirs.temp end
      return ''
    end,
    log = function(m) logs[#logs + 1] = m end,
    error = function(m) logs[#logs + 1] = 'ERROR ' .. m end,
  }

  return logs
end

-- ---------------------------------------------------------------- scenario runner

local failures = 0

local function check(label, cond, detail)
  if cond then
    print('  PASS  ' .. label)
  else
    failures = failures + 1
    print('  FAIL  ' .. label .. (detail and ('  -> ' .. detail) or ''))
  end
end

local function reset()
  os.execute('rm -rf "' .. ROOT .. '"')
  os.execute('mkdir -p "' .. ROOT .. '/temp" "' .. ROOT .. '/replay" "' .. ROOT .. '/logs"')
  inUse = {}
  clickButton = nil
  rendered = {}
end

local function writeFile(path, size)
  local f = assert(io.open(path, 'wb'))
  f:write(string.rep('x', size))
  f:close()
end

local function namesIn(dir)
  local out = {}
  for _, n in ipairs(io.scanDir(dir, '*')) do out[n] = true end
  return out
end

local function dirList(dir)
  local t = {}
  for n in pairs(namesIn(dir)) do t[#t + 1] = n end
  table.sort(t)
  return table.concat(t, ', ')
end

local function readFile(p)
  local f = io.open(p, 'rb')
  if not f then return nil end
  local s = f:read('*a')
  f:close()
  return s
end

-- Everything the window has drawn since the last reset(), as one block of text.
local function windowText()
  return table.concat(rendered, '\n')
end

-- Runs the script for `ticks` updates, advancing sim time one second each tick.
local function runTicks(sim, ticks)
  for _ = 1, ticks do
    sim.systemTime = sim.systemTime + 1
    script.update(1)
  end
end

local function newSim(opts)
  opts = opts or {}
  return {
    isOnlineRace = opts.online or false,
    serverName = opts.serverName,
    carId = opts.carId,
    trackId = opts.trackId,
    systemTime = opts.startTime or os.time(),
    resultScreenTime = opts.resultScreenTime,
    raceOverTime = opts.raceOverTime,
  }
end

local function loadScript(dirs, sim)
  local logs = resetGlobals(dirs, sim)
  assert(loadfile(SCRIPT))()
  return logs
end

local RACE_FILE = 'AC_081226-205535_R_ks_mazda_mx5_cup_vhe_interlagos_acf_gp_lfm.acreplay'
local PRACTICE_FILE = 'AC_081226-202116_O_ks_mazda_mx5_cup_vhe_interlagos_acf_gp_lfm.acreplay'

-- ---------------------------------------------------------------- tests

print('1. never touches anything in replay/temp, whatever the file is')
do
  reset()
  local dirs = { temp = ROOT .. '/temp', replay = ROOT .. '/replay' }

  -- Everything AC leaves there: a race autosave, a practice one, one from days
  -- ago, one still growing, and one AC still holds open.
  local files = {
    RACE_FILE,
    PRACTICE_FILE,
    'AC_051226-105537_R_ks_mazda_mx5_cup_g333_sachsenring_2022_lfm_event.acreplay',
    'AC_071226-101010_R_ks_mazda_mx5_cup_vhe_interlagos.acreplay',
    'AC_061226-090000_O_ks_mazda_mx5_cup_vhe_interlagos.acreplay',
  }
  for _, name in ipairs(files) do writeFile(dirs.temp .. '/' .. name, 2048) end
  os.execute('touch -d "2026-12-05 10:55:37" "' .. dirs.temp .. '/' .. files[3] .. '"')
  inUse[dirs.temp .. '/' .. files[5]] = true

  -- An online race, which is exactly the case that used to be renamed and moved.
  local sim = newSim({
    online = true,
    serverName = 'lowfuelmotorsport.com | 345977|1',
    carId = 'ks_mazda_mx5_cup',
    trackId = 'vhe_interlagos',
  })
  loadScript(dirs, sim)
  runTicks(sim, 8)

  -- One more tick while it is still growing, for completeness.
  local growing = dirs.temp .. '/' .. files[4]
  local f = assert(io.open(growing, 'ab'))
  f:write(string.rep('y', 512))
  f:close()
  runTicks(sim, 5)

  for _, name in ipairs(files) do
    check('left alone: ' .. name, namesIn(dirs.temp)[name],
      'temp has: ' .. dirList(dirs.temp))
  end
  check('replay folder untouched', next(namesIn(dirs.replay)) == nil,
    'replay has: ' .. dirList(dirs.replay))
end

print('2. renders both windows without erroring')
do
  reset()
  local dirs = { temp = ROOT .. '/temp', replay = ROOT .. '/replay' }
  writeFile(dirs.temp .. '/' .. RACE_FILE, 2048)
  local sim = newSim({
    online = true,
    serverName = 'lowfuelmotorsport.com | 345977|1',
    carId = 'ks_mazda_mx5_cup',
    trackId = 'vhe_interlagos',
  })
  loadScript(dirs, sim)
  runTicks(sim, 5)

  local okMain, errMain = pcall(script.windowMain, nil)
  local okSet, errSet = pcall(script.windowSettings)
  check('windowMain runs', okMain, tostring(errMain))
  check('windowSettings runs', okSet, tostring(errSet))
  check('replay folder left as it was', next(namesIn(dirs.replay)) == nil,
    'replay has: ' .. dirList(dirs.replay))
end

print('3. has no opt-in for practice: it stays in temp, and the window says so')
do
  reset()
  local dirs = { temp = ROOT .. '/temp', replay = ROOT .. '/replay' }
  local path = dirs.temp .. '/' .. PRACTICE_FILE
  writeFile(path, 2048)

  -- A real LFM practice server: online, but carries no race ID at all.
  local sim = newSim({
    online = true,
    serverName = 'lowfuelmotorsport.com | Mazda Cup | DRY Practice 3 EU | S24W9 #LFMPREU',
    carId = 'ks_mazda_mx5_cup',
    trackId = 'vhe_interlagos',
  })
  loadScript(dirs, sim)
  runTicks(sim, 5)

  -- Opening the settings window used to be how you opted practice in. There is
  -- no such switch any more, so nothing here can set the file loose.
  local okSettings, errSettings = pcall(script.windowSettings)
  check('settings window runs', okSettings, tostring(errSettings))
  runTicks(sim, 5)

  check('left in temp', namesIn(dirs.temp)[PRACTICE_FILE],
    'temp has: ' .. dirList(dirs.temp))
  check('replay folder untouched', next(namesIn(dirs.replay)) == nil)

  local okMain, errMain = pcall(script.windowMain, nil)
  check('main window runs', okMain, tostring(errMain))
  local shown = windowText()
  check('the window says practice is saved by hand',
    shown:find('not saved automatically', 1, true) ~= nil, 'window=' .. shown)
  check('and does not promise an automatic date-named save',
    shown:find('it will be named with the date', 1, true) == nil, 'window=' .. shown)
end

print('4. reports the live state when there is nothing to do')
do
  reset()
  local dirs = { temp = ROOT .. '/temp', replay = ROOT .. '/replay' }
  -- The real LFM practice server name: online, but carries no race ID, and no
  -- replay file has appeared yet.
  local sim = newSim({
    online = true,
    serverName = 'lowfuelmotorsport.com | Mazda Cup | DRY Practice 3 EU | S24W9 #LFMPREU',
    carId = 'ks_mazda_mx5_cup',
    trackId = 'vhe_interlagos',
  })
  loadScript(dirs, sim)
  runTicks(sim, 5)

  local okMain, errMain = pcall(script.windowMain, nil)
  check('windowMain runs', okMain, tostring(errMain))
  local shown = windowText()
  check('does not claim it is waiting for an online session',
    shown:find('Waiting for an online session', 1, true) == nil, 'window=' .. shown)
  check('says it is online but has no race ID',
    shown:find('Online, but no race ID in', 1, true) ~= nil, 'window=' .. shown)
  check('quotes the raw server name it failed on',
    shown:find('S24W9 #LFMPREU', 1, true) ~= nil, 'window=' .. shown)
end

print('5. saves the replay itself when the session ends, named with the race ID')
do
  reset()
  local dirs = { temp = ROOT .. '/temp', replay = ROOT .. '/replay' }

  local savedAs, savedCount = nil, 0
  package.preload['shared/ui/replay'] = function()
    return {
      getReplayTotalFrames = function() return 5000 end,
      getReplayTotalTime = function() return 120 end,
      saveReplay = function(name)
        savedAs = name
        savedCount = savedCount + 1
        return true
      end,
    }
  end

  local sim = newSim({
    online = true,
    serverName = 'lowfuelmotorsport.com | 345977|1',
    carId = 'ks_mazda_mx5_cup',
    trackId = 'vhe_interlagos',
  })
  loadScript(dirs, sim)
  runTicks(sim, 5)

  check('nothing saved while the session is running',
    savedCount == 0, 'saved ' .. tostring(savedCount) .. ' times')

  sim.isSessionFinished = true
  runTicks(sim, 3)

  check('saved once the session finished',
    savedAs == '345977 Mazda MX5 Cup GP Endurance - Interlagos',
    'got ' .. tostring(savedAs))
  check('saved exactly once', savedCount == 1, 'saved ' .. savedCount .. ' times')

  runTicks(sim, 5)
  check('still only one save after more ticks',
    savedCount == 1, 'saved ' .. savedCount .. ' times')

  -- AC's own auto-save would land afterwards. It must not be moved as well, or
  -- the same session turns up twice under two different names.
  writeFile(dirs.temp .. '/' .. RACE_FILE, 2048)
  runTicks(sim, 5)
  check('AC auto-save file left alone once we have saved it',
    namesIn(dirs.temp)[RACE_FILE], 'temp has: ' .. dirList(dirs.temp))
  check('nothing was moved out of temp', dirList(dirs.replay) == '',
    'replay has: ' .. dirList(dirs.replay))

  local okMain, errMain = pcall(script.windowMain, nil)
  check('windowMain runs', okMain, tostring(errMain))
  local shown = windowText()
  check('the window says what was saved',
    shown:find('Saved 345977 Mazda MX5 Cup GP Endurance - Interlagos.acreplay', 1, true) ~= nil,
    'window=' .. shown)

  package.preload['shared/ui/replay'] = nil
  package.loaded['shared/ui/replay'] = nil
end

print('6. leaves a local session alone')
do
  reset()
  local dirs = { temp = ROOT .. '/temp', replay = ROOT .. '/replay' }
  writeFile(dirs.temp .. '/' .. PRACTICE_FILE, 2048)

  local savedCount = 0
  package.preload['shared/ui/replay'] = function()
    return {
      getReplayTotalFrames = function() return 5000 end,
      getReplayTotalTime = function() return 120 end,
      saveReplay = function() savedCount = savedCount + 1 return true end,
    }
  end

  local sim = newSim({ online = false, carId = 'ks_mazda_mx5_cup', trackId = 'vhe_interlagos' })
  loadScript(dirs, sim)
  runTicks(sim, 5)
  sim.isSessionFinished = true
  runTicks(sim, 5)

  check('no save for a local session', savedCount == 0, 'saved ' .. savedCount .. ' times')
  check('local replay left in temp', namesIn(dirs.temp)[PRACTICE_FILE],
    'temp has: ' .. dirList(dirs.temp))
  check('replay folder untouched', dirList(dirs.replay) == '',
    'replay has: ' .. dirList(dirs.replay))

  package.preload['shared/ui/replay'] = nil
  package.loaded['shared/ui/replay'] = nil
end

print('7. does not save practice when a session ends, only races')
do
  reset()
  local dirs = { temp = ROOT .. '/temp', replay = ROOT .. '/replay' }

  local savedAs, savedCount = nil, 0
  package.preload['shared/ui/replay'] = function()
    return {
      getReplayTotalFrames = function() return 5000 end,
      getReplayTotalTime = function() return 120 end,
      saveReplay = function(name)
        savedAs = name
        savedCount = savedCount + 1
        return true
      end,
    }
  end

  -- A real LFM practice server: online, but carries no race ID at all.
  local sim = newSim({
    online = true,
    serverName = 'lowfuelmotorsport.com | Mazda Cup | DRY Practice 3 EU | S24W9 #LFMPREU',
    carId = 'ks_mazda_mx5_cup',
    trackId = 'vhe_interlagos',
  })
  local logs = loadScript(dirs, sim)
  runTicks(sim, 5)

  sim.isSessionFinished = true
  runTicks(sim, 5)

  check('nothing saved at session end', savedCount == 0,
    'saved ' .. tostring(savedAs))
  local skips = 0
  for _, m in ipairs(logs) do
    if m:find('auto-save skipped: session ended, but only races are saved automatically', 1, true) then
      skips = skips + 1
    end
  end
  check('the reason is on record', skips > 0, 'logs: ' .. table.concat(logs, ' | '))

  package.preload['shared/ui/replay'] = nil
  package.loaded['shared/ui/replay'] = nil
end

print('8. the manual save button writes the replay and reports it on screen')
do
  reset()
  local dirs = { temp = ROOT .. '/temp', replay = ROOT .. '/replay' }

  local savedAs = nil
  package.preload['shared/ui/replay'] = function()
    return {
      getReplayTotalFrames = function() return 5000 end,
      getReplayTotalTime = function() return 120 end,
      saveReplay = function(name) savedAs = name return true end,
    }
  end

  -- A practice server: no race ID, so the name has to come from the date.
  local sim = newSim({
    online = true,
    serverName = 'lowfuelmotorsport.com | Mazda Cup | DRY Practice 3 EU | S24W9 #LFMPREU',
    carId = 'ks_mazda_mx5_cup',
    trackId = 'vhe_interlagos',
  })
  local logs = loadScript(dirs, sim)
  runTicks(sim, 5)

  local shown = {}
  _G.ui.textColored = function(t) shown[#shown + 1] = tostring(t) return false end

  clickButton = 'Save replay now'
  local okWindow, errWindow = pcall(script.windowMain, nil)
  check('window runs with the button pressed', okWindow, tostring(errWindow))

  check('replay saved under the date name plus "manual"',
    type(savedAs) == 'string' and savedAs:match('^%d%d%d%d%-%d%d%-%d%d .* manual$') ~= nil,
    'got ' .. tostring(savedAs))

  local reported = false
  for _, s in ipairs(shown) do
    if s:sub(1, 6) == 'Saved ' and s:find('manual', 1, true) then reported = true end
  end
  check('the result, "manual" and all, is shown straight under the button', reported,
    'shown: ' .. table.concat(shown, ' | '))

  local logged = false
  for _, m in ipairs(logs) do if m:find('manual save: Saved', 1, true) then logged = true end end
  check('and written to the log', logged, 'logs: ' .. table.concat(logs, ' | '))

  -- A failure has to be visible too: "the button did nothing" is exactly what
  -- this is meant to rule out.
  package.preload['shared/ui/replay'] = nil
  package.loaded['shared/ui/replay'] = nil
  savedAs = nil

  local sim2 = newSim({
    online = true,
    serverName = 'lowfuelmotorsport.com | Mazda Cup | DRY Practice 3 EU | S24W9 #LFMPREU',
    carId = 'ks_mazda_mx5_cup',
    trackId = 'vhe_interlagos',
  })
  loadScript(dirs, sim2)
  runTicks(sim2, 5)

  local shown2 = {}
  _G.ui.textColored = function(t) shown2[#shown2 + 1] = tostring(t) return false end
  clickButton = 'Save replay now'
  pcall(script.windowMain, nil)

  check('nothing saved without the replay library', savedAs == nil, 'saved ' .. tostring(savedAs))
  local failed = false
  for _, s in ipairs(shown2) do if s:find('Replay library unavailable', 1, true) then failed = true end end
  check('the failure is shown under the button', failed, 'shown: ' .. table.concat(shown2, ' | '))
end

print('9. says why the automatic save was skipped instead of failing quietly')
do
  reset()
  local dirs = { temp = ROOT .. '/temp', replay = ROOT .. '/replay' }
  writeFile(dirs.temp .. '/' .. PRACTICE_FILE, 2048)

  local savedCount = 0
  package.preload['shared/ui/replay'] = function()
    return {
      getReplayTotalFrames = function() return 5000 end,
      getReplayTotalTime = function() return 120 end,
      saveReplay = function() savedCount = savedCount + 1 return true end,
    }
  end

  -- Practice: only races are ever saved automatically.
  local sim = newSim({
    online = true,
    serverName = 'lowfuelmotorsport.com | Mazda Cup | DRY Practice 3 EU | S24W9 #LFMPREU',
    carId = 'ks_mazda_mx5_cup',
    trackId = 'vhe_interlagos',
  })
  local logs = loadScript(dirs, sim)
  runTicks(sim, 5)
  sim.isSessionFinished = true
  runTicks(sim, 10)

  local function count(needle)
    local n = 0
    for _, m in ipairs(logs) do if m:find(needle, 1, true) then n = n + 1 end end
    return n
  end

  check('nothing saved when the session had no race ID', savedCount == 0,
    'saved ' .. savedCount .. ' times')
  check('the reason is logged',
    count('auto-save skipped: session ended, but only races are saved automatically') > 0,
    'logs: ' .. table.concat(logs, ' | '))
  check('logged once, not once per tick of the results screen',
    count('auto-save skipped:') == 1, 'logged ' .. count('auto-save skipped:') .. ' times')

  check('and the temp file was not touched along the way',
    namesIn(dirs.temp)[PRACTICE_FILE], 'temp has: ' .. dirList(dirs.temp))

  package.preload['shared/ui/replay'] = nil
  package.loaded['shared/ui/replay'] = nil
end

print('10. writes its decisions to a file that survives a restart of AC')
do
  reset()
  local dirs = { temp = ROOT .. '/temp', replay = ROOT .. '/replay' }
  local REASON = 'auto-save skipped: session ended, but only races are saved automatically'

  local sim = newSim({
    online = true,
    serverName = 'lowfuelmotorsport.com | Mazda Cup | DRY Practice 3 EU | S24W9 #LFMPREU',
    carId = 'ks_mazda_mx5_cup',
    trackId = 'vhe_interlagos',
  })
  loadScript(dirs, sim)
  runTicks(sim, 5)
  sim.isSessionFinished = true
  runTicks(sim, 5)

  local eventsPath = ROOT .. '/logs/RaceSaver-events.txt'
  local body = readFile(eventsPath)
  check('the decision reached the file', body ~= nil and body:find(REASON, 1, true) ~= nil,
    'file: ' .. tostring(body))

  -- CSP wipes ac.log() on the next launch of AC, which is exactly when the
  -- interesting decisions happen. The file has to outlive the script itself.
  loadScript(dirs, sim)
  runTicks(sim, 5)
  sim.isSessionFinished = true
  runTicks(sim, 5)
  local body2 = readFile(eventsPath)
  check('still there after the script restarts', body2 ~= nil and body2:find(REASON, 1, true) ~= nil,
    'file: ' .. tostring(body2))
  check('appended, not overwritten', body2 ~= nil and #body2 >= #body,
    'was ' .. tostring(body and #body) .. ' bytes, now ' .. tostring(body2 and #body2))
  check('each line stamped with a date and time', body2 ~= nil and
    body2:find('%d%d%d%d%-%d%d%-%d%d %d%d:%d%d:%d%d  ', 1) ~= nil,
    'file: ' .. tostring(body2))
end

print('')
if failures > 0 then
  print(failures .. ' FAILURE(S)')
  os.exit(1)
end
print('All checks passed.')
