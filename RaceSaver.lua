-- RaceSaver
--
-- Captures the race ID from the server name while you are in an online session, then
-- asks AC to save the replay under a name of our choosing when the session ends, so
-- races are findable without renaming anything by hand.
--
--   LFM server name : lowfuelmotorsport.com | 345977|1
--   result          : 345977 Mazda MX5 Cup GP Endurance - Interlagos.acreplay
--
-- Practice servers carry no race ID at all, so they are never saved
-- automatically - only by hand from the button in the window:
--   practice server : lowfuelmotorsport.com | Mazda Cup | DRY Practice 3 EU | S24W9 #LFMPREU
--   manual save     : 2026-12-09 Mazda MX5 Cup Interlagos manual.acreplay
--
-- Qualifying runs on the same server as the race, so its name carries the race
-- ID too. The session type is checked as well and only a race saves itself:
-- qualifying sessions are not kept, their own autosave stays in replay/temp.
--
-- The writing is done by CSP's shared replay library: replay.saveReplay(name)
-- appends .acreplay itself and writes straight into replay/, so nothing has to be
-- renamed or moved afterwards. It is asked for once, on the way into the results
-- screen.
--
-- replay/temp is never opened, renamed or moved: if this app cannot save a race,
-- AC's own autosave file stays exactly where AC wrote it, for you to find. The
-- manual button in the window is how practice replays get saved at all.
--
-- A limit on how many replays are kept in replay/ can be set in the settings.
-- Once a save puts the folder over that number, the oldest replays in it are
-- deleted to bring it back down. Everything in replay/ counts, race replays and
-- practice replays alike - but nothing outside it: replay/temp and local
-- replays are never counted and never removed.
--
-- Every decision is also appended to logs/RaceSaver-events.txt, which outlives the
-- ac.log() lines CSP overwrites on each launch of AC.

local VERSION = '3.2.0'

local GRACE_SECONDS = 120 -- how long a captured race ID stays usable after leaving an online session
-- After the finish line the replay is not written straight away. The write is a
-- synchronous dump of the whole buffer, so it stutters for a moment, and it
-- should land once the car is out of the way: stopped, whether you parked it
-- yourself or the teleport-to-pits button put it in the box. Online you cannot
-- pause unless the car has stopped, and you cannot leave the server without
-- stopping either, so a stop always turns up.
local STOP_SPEED_KMH = 2 -- below this the car counts as stopped

-- ac.SessionType, which is what tells a qualifying session on the race server
-- apart from the race itself.
local SESSION_RACE = 3
local NON_RACE_SESSIONS = { [1] = 'practice', [2] = 'qualifying' }

local settings = ac.storage({
  enabled = true,
  maxRaces = 0, -- how many replays to keep in replay/; 0 keeps every one of them
})

-- session info
local serverName = nil   -- last server name seen, kept for display
local raceId = nil       -- parsed race ID, cleared once the grace period expires
local carId, trackId = nil, nil
local lastOnlineAt = nil -- time we last saw ourselves in an online race

local history = {} -- newest first, for the window
local elapsed = 0
local lastOutcome = nil    -- most recent save result, shown for a minute
local lastOutcomeAt = 0
local manualResult = nil   -- what the "Save replay now" button last reported
local manualOk = false     -- ...and whether it was a success
local autoSkipReason = nil -- why the automatic save was skipped, logged once per session

-- the save-the-replay-itself path
local sessionOver = false  -- edge detector for "this session has finished"
local awaitingSince = nil  -- when the results first appeared, for the status line
local autoSavedAt = nil    -- when we saved this session ourselves
local autoSaveResult = nil -- what saveReplay said about it

-- the race limit
local pruneLog = {}     -- newest first: what the limit has taken out
local lastPrune = nil   -- how the most recent check went, for the settings window
local replayCount = nil  -- replays in replay/, refreshed at most every few seconds
local replayCountAt = nil

-- CSP's replay library, if this script has the Game API access it needs.
local replayLib, replayLibTried = nil, false
local function replayLibrary()
  if not replayLibTried then
    replayLibTried = true
    local ok, lib = pcall(require, 'shared/ui/replay')
    if ok and type(lib) == 'table' then replayLib = lib end
  end
  return replayLib
end

local function nowSeconds()
  local sim = ac.getSim()
  local t = sim and sim.systemTime
  if type(t) == 'number' and t > 0 then return t end
  return elapsed
end

local function joinPath(dir, name)
  if type(dir) ~= 'string' or dir == '' then return name end
  local last = dir:sub(-1)
  if last == '/' or last == '\\' then return dir .. name end
  local sep = dir:find('\\', 1, true) and '\\' or '/'
  return dir .. sep .. name
end

-- LFM puts the race ID between two separators: "lowfuelmotorsport.com | 345977|1".
-- The loose fallback keeps this working if LFM ever changes the prefix.
local function parseRaceId(name)
  if type(name) ~= 'string' then return nil end
  local id = name:match('|%s*(%d+)%s*|')
  if id then return id end
  for num in name:gmatch('%d+') do
    if #num >= 5 and #num <= 7 then return num end
  end
  return nil
end

-- The race ID for the session we are actually in, read fresh from the server
-- name. Deliberately not the stored raceId: that survives a change of server
-- for the grace period, so after a race it would otherwise name the next
-- practice session with the old race's number.
local function currentRaceId()
  local sn = ac.getServerName()
  if type(sn) == 'string' and sn ~= '' then return parseRaceId(sn) end
  return raceId -- already back in the menu, so keep what was captured
end

-- Strip anything Windows will not accept in a filename, then tidy up the spacing.
local function sanitize(s)
  s = tostring(s or '')
  s = s:gsub('[%c]', ' ')
  s = s:gsub('[\\/:*?"<>|]', ' ')
  s = s:gsub('%s+', ' ')
  s = s:gsub('^%s+', '')
  s = s:gsub('%s+$', '')
  s = s:gsub('[%.%s]+$', '')
  return s
end

local function dash(s)
  if type(s) == 'string' and s ~= '' then return s end
  return '-'
end

-- The session's date, for replays that have no race ID to be named with.
-- os.date is not documented as available to apps, so fall back to the
-- CSP-provided equivalent that works from a timestamp.
local function dateStamp(ts)
  if type(ts) ~= 'number' or ts <= 0 then return nil end
  local fmt = '%Y-%m-%d'
  if type(os.date) == 'function' then
    local ok, s = pcall(os.date, fmt, ts)
    if ok and type(s) == 'string' and #s == 10 then return s end
  end
  if type(os.dateGlobal) == 'function' then
    local ok, s = pcall(os.dateGlobal, fmt, ts)
    if ok and type(s) == 'string' and #s == 10 then return s end
  end
  return nil
end

-- Date and time, looked up separately: neither os.date nor os.dateGlobal is
-- guaranteed to exist, and only one of them is needed to get each half.
local function stamp(ts)
  local d = dateStamp(ts)
  local t
  if type(os.date) == 'function' then
    local ok, s = pcall(os.date, '%H:%M:%S', ts)
    if ok and type(s) == 'string' then t = s end
  end
  if t == nil and type(os.dateGlobal) == 'function' then
    local ok, s = pcall(os.dateGlobal, '%H:%M:%S', ts)
    if ok and type(s) == 'string' then t = s end
  end
  return (d or '?') .. ' ' .. (t or '?')
end

-- Every decision goes to ac.log(), but CSP overwrites that log on the next
-- launch of AC - and leaving or restarting right after a session is exactly
-- when the interesting decisions happen. The same lines are mirrored into a
-- file in the logs folder so "why was this not saved" survives a restart.
local eventPath, eventPathTried = nil, false
local function logEvent(msg)
  ac.log('[RaceSaver] ' .. msg)
  if not eventPathTried then
    eventPathTried = true
    local ok, dir = pcall(ac.getFolder, ac.FolderID.Logs)
    eventPath = ok and type(dir) == 'string' and dir ~= '' and joinPath(dir, 'RaceSaver-events.txt') or false
  end
  if not eventPath then return end
  pcall(function()
    if io.fileSize(eventPath) > 256 * 1024 then
      io.move(eventPath, joinPath(ac.getFolder(ac.FolderID.Logs), 'RaceSaver-events-prev.txt'), true)
    end
    local f = io.open(eventPath, 'a')
    if f then
      f:write(stamp(nowSeconds()), '  ', msg, '\n')
      f:close()
    end
  end)
end

-- What a replay from this session should be called: the race ID when there is
-- one, the date otherwise, then car and track. Returns nil if that leaves
-- nothing worth writing.
local function buildBaseName(id, mtime)
  local carName = carId and ac.getCarNameByID(carId) or ''
  local trackName = trackId and ac.getTrackNameByID(trackId) or ''
  local prefix = id or dateStamp(mtime or nowSeconds())
  if prefix == nil then return nil end
  local base = sanitize(prefix .. ' ' .. carName .. ' ' .. trackName)
  if base == '' then return nil end
  return base
end

local function note(from, to, ok)
  table.insert(history, 1, { from = from, to = to, ok = ok })
  while #history > 8 do table.remove(history) end
end

-- A replay, by extension. Case-insensitive: AC writes ".acreplay", but nothing
-- stops a file copied in by hand arriving as ".ACREPLAY".
local function isReplayFile(name)
  return tostring(name or ''):lower():sub(-9) == '.acreplay'
end

-- Every replay sitting in replay/, oldest first. Naming does not come into it:
-- this app's race IDs, the hand-named ones and the date-named practice saves
-- are all counted and all eligible. Directories are skipped so something called
-- "345999 backup" is neither counted nor a deletion candidate, and files with
-- no readable timestamp are left out rather than sorted to the front where they
-- would be deleted first.
local function listReplays(dir)
  local out = {}
  for _, name in ipairs(io.scanDir(dir, '*') or {}) do
    if isReplayFile(name) then
      local path = joinPath(dir, name)
      if not io.dirExists(path) then
        local mtime = io.lastWriteTime(path)
        if type(mtime) == 'number' and mtime > 0 then
          out[#out + 1] = { path = path, name = name, mtime = mtime }
        end
      end
    end
  end
  table.sort(out, function(a, b)
    if a.mtime ~= b.mtime then return a.mtime < b.mtime end
    return a.name < b.name -- same second: still deterministic
  end)
  return out
end

local function replayDir()
  local dir = ac.getFolder(ac.FolderID.Replays)
  if type(dir) == 'string' and dir ~= '' then return dir end
  return nil
end

-- Replays on disk, re-read at most every couple of seconds. io.scanDir
-- plus a stat per file is not something to run on every frame of the settings
-- window.
local function replayCountNow()
  local now = nowSeconds()
  if replayCount ~= nil and replayCountAt ~= nil and (now - replayCountAt) < 2 then
    return replayCount
  end
  replayCountAt = now
  local dir = replayDir()
  replayCount = dir and #listReplays(dir) or nil
  return replayCount
end

-- Bring replay/ back down to the limit by deleting the oldest replays in it.
-- `keepPath` is the file just written: it is counted, but never a candidate,
-- so a limit of 1 means "keep only this one" rather than "delete everything".
-- Only replay/ itself is looked at - replay/temp and local replays are never
-- listed, so they can never be counted or removed.
local function pruneRaces(keepPath)
  local dir = replayDir()
  if dir == nil then
    lastPrune = 'Replay folder not found, nothing checked'
    return false
  end

  local replays = listReplays(dir)
  local limit = type(settings.maxRaces) == 'number' and math.floor(settings.maxRaces) or 0
  replayCount = #replays
  replayCountAt = nowSeconds()

  if limit <= 0 then
    lastPrune = #replays .. ' replays on disk, no limit set'
    return false
  end

  if #replays <= limit then
    lastPrune = #replays .. ' replays on disk, limit ' .. limit .. ' - nothing to remove'
    return false
  end

  local total = #replays
  local removed = {}
  local blocked = nil
  for _, item in ipairs(replays) do
    if total <= limit then break end
    if keepPath ~= nil and io.arePathsEqual(item.path, keepPath) then
      -- the file that has just been written; counted above, never deleted
    elseif io.fileInUse(item.path) then
      -- Stopping rather than carrying on: carrying on would delete newer replays
      -- to compensate for an older one that will not go, which is the opposite
      -- of what the limit is for. Retried on the next save instead.
      blocked = item.name .. ' is in use'
      logEvent('replay limit: ' .. item.name .. ' is in use, nothing removed')
      break
    elseif io.deleteFile(item.path) then
      total = total - 1
      removed[#removed + 1] = item.name
      logEvent('replay limit: removed ' .. item.name)
    else
      blocked = item.name .. ' could not be deleted'
      logEvent('replay limit: could not remove ' .. item.name)
      break
    end
  end

  for _, name in ipairs(removed) do
    table.insert(pruneLog, 1, 'Deleted ' .. name)
  end
  while #pruneLog > 6 do table.remove(pruneLog) end

  replayCount = nil -- the folder changed, so the cached count is stale
  replayCountAt = nil

  if #removed > 0 then
    lastPrune = string.format('Removed %d, %d left (limit %d)', #removed, total, limit)
    if blocked then lastPrune = lastPrune .. '; stopped early: ' .. blocked end
  else
    lastPrune = 'Over the limit of ' .. limit .. ' but nothing removed'
    if blocked then lastPrune = lastPrune .. '; ' .. blocked end
  end
  logEvent(lastPrune)
  return #removed > 0
end

-- Ask CSP to write the replay itself, under the name we want, straight into the
-- replay folder. On failure the window says so and the file stays where it was
-- found: nothing is ever picked up out of replay/temp.
-- `tag` (currently only "manual") is appended to the name so a hand-made copy
-- never takes the place of - or looks identical to - the automatic one.
local function saveNow(tag)
  local lib = replayLibrary()
  local id = currentRaceId()
  local base = buildBaseName(id, nowSeconds())
  if base ~= nil and type(tag) == 'string' and tag ~= '' then base = base .. ' ' .. tag end

  local fail
  if lib == nil then
    fail = 'Replay library unavailable, not saved'
  elseif base == nil then
    fail = 'Nothing to name the replay with, not saved'
  end

  if fail == nil then
    -- An empty buffer would only produce a junk file, so check first.
    local okF, frames = pcall(lib.getReplayTotalFrames)
    if okF and type(frames) == 'number' and frames <= 0 then
      fail = 'Nothing recorded, so nothing saved'
    end
  end

  if fail then
    lastOutcome = fail
    lastOutcomeAt = nowSeconds()
    logEvent(fail)
    return fail, false
  end

  -- saveReplay takes a bare name and appends .acreplay itself.
  local ok, res = pcall(lib.saveReplay, base)
  local good = ok and res == true
  local detail = good and ('Saved ' .. base .. '.acreplay')
    or ('saveReplay failed: ' .. tostring(res))

  lastOutcome = detail
  lastOutcomeAt = nowSeconds()
  note('replay buffer', base .. '.acreplay', good)
  logEvent(detail)

  -- Records that a save happened, for the status line and the event log;
  -- nothing else keys off it any more.
  if good then
    autoSavedAt = nowSeconds()
    -- Every save puts one more file in replay/, so every save checks the limit
    -- - not just the races. A practice save can be what pushes it over.
    local dir = replayDir()
    pcall(pruneRaces, dir and joinPath(dir, base .. '.acreplay') or nil)
  end
  return detail, good
end

-- Whether the car is out of the way for the replay to be written: standing
-- still. One trigger and nothing else - a stop is also the precondition for
-- leaving an online server, so waiting for one can never wait forever. A car
-- state we cannot read is not a reason to hold the save hostage either: write
-- it now.
local function clearToSave()
  local car = ac.getCar and ac.getCar(0) or nil
  if car == nil then return true end
  local speed = tonumber(car.speedKmh)
  return speed == nil or speed < STOP_SPEED_KMH
end

-- What kind of session just ended, when it was not a race: 'practice',
-- 'qualifying', or 'not a race' for anything else. Nil means it was a race - or
-- that CSP will not say, which the SDK warns can happen online. Either way we
-- save: losing a race replay would be far worse than an extra file the race
-- then overwrites.
local function nonRaceKind(sim)
  if ac.getSession == nil or type(sim.currentSessionIndex) ~= 'number' then return nil end
  local ok, s = pcall(ac.getSession, sim.currentSessionIndex)
  local t = ok and s ~= nil and s.type or nil
  if type(t) ~= 'number' or t == SESSION_RACE then return nil end
  return NON_RACE_SESSIONS[t] or 'not a race'
end

local function tick()
  local sim = ac.getSim()

  -- There is no session-end callback, so watch the two booleans that flip when
  -- one is over. resultScreenTime and raceOverTime look like candidates but are
  -- settings: both sit >= 0 from the very first tick, so they never change.
  if sim then
    local over = sim.isSessionFinished == true or sim.isLookingAtSessionResults == true
    if over and not sessionOver then
      sessionOver = true
      awaitingSince = nowSeconds()
      -- A manual mid-session save is not the final one, so start the decision
      -- afresh: the save itself waits for the car to stop first.
      autoSavedAt = nil
      autoSaveResult = nil
      logEvent('session over')
    elseif not over then
      -- A new session under way: everything from the last one is stale.
      sessionOver = false
      awaitingSince = nil
      autoSavedAt = nil
      autoSaveResult = nil
      autoSkipReason = nil
    end

    -- One attempt per session, but only once the facts it needs are known.
    -- lastOnlineAt and the server name can land on the tick after the edge,
    -- so this deliberately re-checks rather than latching straight away. The
    -- skip reasons are decided straight away - practice never waits on anything
    -- - while the actual write waits for the car to be out of the way: see
    -- clearToSave().
    if over and autoSavedAt == nil and autoSaveResult == nil and settings.enabled
      and awaitingSince ~= nil then
      local recentlyOnline = lastOnlineAt ~= nil and (nowSeconds() - lastOnlineAt) <= GRACE_SECONDS
      -- Only races save themselves; practice and qualifying are only ever
      -- saved by hand.
      local skip
      if not recentlyOnline then
        skip = 'session ended, but nothing seen online in the last ' .. GRACE_SECONDS .. ' s'
      elseif currentRaceId() == nil then
        skip = 'session ended, but only races are saved automatically'
      else
        -- Same server as the race, so the race ID is there all the same: the
        -- session type is what tells qualifying apart from the race.
        local kind = nonRaceKind(sim)
        if kind ~= nil then
          skip = 'session ended, but it was ' .. kind .. ' - only races are saved automatically'
        end
      end
      if skip ~= nil then
        -- `over` stays true for as long as the results are up, so without this
        -- guard the reason would be repeated every tick of that screen.
        if autoSkipReason ~= skip then
          autoSkipReason = skip
          logEvent('auto-save skipped: ' .. skip)
        end
      elseif clearToSave() then
        autoSkipReason = nil
        local ok, detail = pcall(saveNow)
        autoSaveResult = ok and detail or ('save failed: ' .. tostring(detail))
      end
    end
  end

  if sim and sim.isOnlineRace then
    lastOnlineAt = nowSeconds()

    local sn = ac.getServerName()
    if type(sn) == 'string' and sn ~= '' then
      serverName = sn
      local id = parseRaceId(sn)
      if id ~= nil and id ~= raceId then
        raceId = id
        logEvent('race ID ' .. id .. ' from "' .. sn .. '"')
      end
    end

    local cid = ac.getCarID(0)
    if type(cid) == 'string' and cid ~= '' then carId = cid end
    local tid = ac.getTrackID()
    if type(tid) == 'string' and tid ~= '' then trackId = tid end
  elseif lastOnlineAt ~= nil and (nowSeconds() - lastOnlineAt) > GRACE_SECONDS then
    -- Cleared even when no race ID was ever found, so a practice-only session
    -- still gets a fresh window next time round.
    raceId, carId, trackId = nil, nil, nil
  end
end

-- What the window should say: the most recent save result, otherwise the live
-- state. The old startup default ("waiting for an online session") stuck forever
-- whenever there was simply nothing to do, which read as the online detection
-- being broken.
local function statusText()
  -- Once a session has been saved it stays on screen, not just for a moment.
  if autoSavedAt ~= nil and autoSaveResult then
    return autoSaveResult
  end

  -- Waiting for the car to stop before the replay is written: say so, or
  -- the window sits still and looks like it has done nothing. Not for a session
  -- we have already decided to leave alone.
  if sessionOver and awaitingSince ~= nil and autoSaveResult == nil and autoSkipReason == nil
    and settings.enabled and currentRaceId() ~= nil
    and lastOnlineAt ~= nil and (nowSeconds() - lastOnlineAt) <= GRACE_SECONDS then
    local waited = math.floor(nowSeconds() - awaitingSince)
    return string.format('Waiting for you to stop before saving... (%d s)', waited)
  end

  if lastOutcome and (nowSeconds() - lastOutcomeAt) <= 60 then
    return lastOutcome
  end

  -- Something ended that is deliberately left alone: say why, or the window
  -- just looks idle after the session.
  if autoSkipReason ~= nil then
    return autoSkipReason
  end

  if not settings.enabled then return 'Disabled.' end

  local sim = ac.getSim()
  local online = sim ~= nil and sim.isOnlineRace == true
  local id = currentRaceId()

  if id ~= nil then
    if online then
      return 'Online with race ID ' .. id .. '; the replay is saved the moment you stop.'
    end
    if lastOnlineAt and (nowSeconds() - lastOnlineAt) <= GRACE_SECONDS then
      local left = math.ceil(GRACE_SECONDS - (nowSeconds() - lastOnlineAt))
      return 'Race ID ' .. id .. ' held for another ' .. left .. ' s.'
    end
    return 'Not in an online session.'
  end

  if online then
    return 'Online, but no race ID in "' .. dash(serverName) ..
      '"; not saved automatically - use Save replay now if you want it.'
  end
  return 'Not in an online session.'
end

-- A new session needs a fresh end-of-session watch. Not triggered for the very
-- first session (scripts load after it has already begun), which is fine: the
-- initial nil/false state already means "nothing seen yet".
pcall(function()
  ac.onSessionStart(function()
    sessionOver = false
    awaitingSince = nil
    autoSavedAt = nil
    autoSaveResult = nil
    autoSkipReason = nil
    -- The last manual save belongs to the session that just finished.
    manualResult = nil
    manualOk = false
  end)
end)

function script.update(dt)
  dt = dt or 0
  elapsed = elapsed + dt
  pcall(tick)
end

function script.windowMain(_)
  -- Opening the window also drives the app, so a rename still happens even if
  -- the update loop was not running for some reason.
  pcall(tick)

  ui.header('Race Saver v' .. VERSION)
  ui.text('Server: ' .. dash(serverName))
  ui.text('Race ID: ' .. dash(currentRaceId()))
  ui.text('Car: ' .. dash(carId and ac.getCarNameByID(carId)))
  ui.text('Track: ' .. dash(trackId and ac.getTrackNameByID(trackId)))

  ui.text(statusText())

  ui.separator()
  if ui.button('Save replay now') then
    -- Escape hatch if the end-of-session detection ever misses one. Kept
    -- independent of `settings`, so it always works when asked.
    local ok, out, good = pcall(saveNow, 'manual')
    manualOk = ok and good == true
    manualResult = ok and tostring(out) or ('save errored: ' .. tostring(out))
    logEvent('manual save: ' .. manualResult)
  end
  -- Shown directly rather than through statusText(), which ranks it behind a
  -- successful session save and so could hide it.
  if manualResult then
    ui.textColored(manualResult, manualOk and rgbm(0.45, 1, 0.55, 1) or rgbm(1, 0.4, 0.4, 1))
  end

  if #history > 0 then
    ui.separator()
    ui.header('Saved to replay folder')
    for _, item in ipairs(history) do
      if item.ok then
        ui.text(item.to)
      else
        ui.textColored('FAILED: ' .. item.from, rgbm(1, 0.35, 0.35, 1))
      end
    end
  end

  -- Amber rather than red: this is the limit working, not a failure.
  if #pruneLog > 0 then
    ui.separator()
    ui.header('Removed for the race limit')
    for _, line in ipairs(pruneLog) do
      ui.textColored(line, rgbm(1, 0.75, 0.4, 1))
    end
  end
end

function script.windowSettings()
  if ui.checkbox('Enabled', settings.enabled) then settings.enabled = not settings.enabled end

  ui.separator()
  ui.header('Race limit')

  local count = replayCountNow()
  if count ~= nil then ui.text(count .. ' replay(s) in replay/') end

  -- A slider rather than a text box: this is a count of files, and Ctrl+click
  -- on a slider still lets an exact number be typed in. The trailing `true` is
  -- integer mode - without it the slider hands back fractions and the label
  -- shows them, which is no use for a count of files.
  local v, changed = ui.slider('##raceLimit', settings.maxRaces, 0, 50,
    'Keep %d replays', true)
  if changed and type(v) == 'number' then
    settings.maxRaces = math.max(0, math.floor(v + 0.5))
  end
  ui.text('0 keeps every replay.')

  -- Lowering the limit would otherwise do nothing until the next race was
  -- saved, which reads as the setting being broken.
  if ui.button('Apply limit now') then
    pcall(pruneRaces, nil)
    logEvent('race limit applied by hand: ' .. (lastPrune or 'nothing to do'))
  end
  if lastPrune then ui.text(lastPrune) end
  ui.text('Only replays in replay/ are removed')
end
