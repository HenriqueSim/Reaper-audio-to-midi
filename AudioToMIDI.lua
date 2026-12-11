-- @description Audio to MIDI: transcribe the selected track with Basic Pitch, quantize, add a MIDI track and export a .mid
-- @version 1.0
--
-- Requires Basic Pitch (free, by Spotify): https://github.com/spotify/basic-pitch
-- See README.md for setup.

--------------------------------------------------------------------------------
-- SETTINGS (edit these if needed)
--------------------------------------------------------------------------------
local BASIC_PITCH     = ""             -- "" = find it automatically (Windows). Or full path to basic-pitch(.exe)
local INSTRUMENT      = "ReaSynth"     -- instrument plugin added to the new MIDI track ("" = none)
local GRID            = 1/4            -- quantize grid in quarter notes: 1/4 = 16th notes, 1/2 = 8th notes
local MONOPHONIC      = true           -- true = one note at a time (voice, sax, bass, lead...). false = allow chords
local FILL_GAPS_UP_TO = 1/2            -- rests up to this length (quarter notes) are removed by extending the previous note. 0 = off
local MIN_NOTE_MS     = 100            -- Basic Pitch ignores notes shorter than this (milliseconds)
local EXPORT_FOLDER   = "MIDI exports" -- created inside the project folder
--------------------------------------------------------------------------------

local r = reaper
local IS_WIN = r.GetOS():match("Win") ~= nil
local SEP = IS_WIN and "\\" or "/"
local TITLE = "Audio to MIDI"

local function msg(text, title) r.ShowMessageBox(text, title or TITLE, 0) end
local function round(x) return math.floor(x + 0.5) end

-- Note durations that read well on a score (in quarter notes), limited to multiples of GRID
local NICE = {}
for _, v in ipairs({ 0.25, 0.5, 0.75, 1, 1.5, 2, 3, 4 }) do
  local k = v / GRID
  if k >= 1 - 1e-9 and math.abs(k - round(k)) < 1e-6 then NICE[#NICE + 1] = v end
end

local function snap_duration(d)
  if #NICE == 0 then return math.max(GRID, round(d / GRID) * GRID) end
  if d > NICE[#NICE] then return math.max(NICE[#NICE], round(d)) end -- long notes: whole beats
  local best = NICE[1]
  for _, v in ipairs(NICE) do
    if math.abs(v - d) < math.abs(best - d) then best = v end
  end
  return best
end

--------------------------------------------------------------------------------
-- Basic Pitch
--------------------------------------------------------------------------------
-- Look for basic-pitch.exe in the usual Python install folders (Windows)
local function find_basic_pitch()
  if BASIC_PITCH ~= "" then return BASIC_PITCH end
  if IS_WIN then
    local la, ad = os.getenv("LOCALAPPDATA"), os.getenv("APPDATA")
    local bases = {}
    if la then bases[#bases + 1] = la .. "\\Python"; bases[#bases + 1] = la .. "\\Programs\\Python" end
    if ad then bases[#bases + 1] = ad .. "\\Python" end
    for _, base in ipairs(bases) do
      local i = 0
      while true do
        local d = r.EnumerateSubdirectories(base, i)
        if not d then break end
        local exe = base .. "\\" .. d .. "\\Scripts\\basic-pitch.exe"
        if r.file_exists(exe) then return exe end
        i = i + 1
      end
    end
  end
  return "basic-pitch" -- fall back to PATH
end

local function run_basic_pitch(audio_path, out_dir)
  local BASIC_PITCH = find_basic_pitch()
  r.RecursiveCreateDirectory(out_dir, 0)
  local cmd = string.format('"%s" "%s" "%s" --save-note-events --minimum-note-length %d',
    BASIC_PITCH, out_dir, audio_path, MIN_NOTE_MS)
  -- Basic Pitch prints emoji; force UTF-8 or Python crashes when REAPER captures its output
  if IS_WIN then
    cmd = 'cmd.exe /C "set PYTHONUTF8=1&& set PYTHONIOENCODING=utf-8&& ' .. cmd .. '"'
  else
    cmd = 'env PYTHONUTF8=1 PYTHONIOENCODING=utf-8 ' .. cmd
  end

  local res = r.ExecProcess(cmd, 0) or ""
  local code, output = res:match("^(%-?%d+)\n?(.*)$")

  local i, csv = 0, nil
  repeat
    local f = r.EnumerateFiles(out_dir, i)
    if f and f:lower():match("%.csv$") then csv = out_dir .. SEP .. f end
    i = i + 1
  until not f or csv

  if not csv then
    return nil, string.format(
      "Basic Pitch did not produce any notes file (exit code %s).\n\n" ..
      "Is Basic Pitch installed? See README. If it is installed but not found, " ..
      "set BASIC_PITCH at the top of the script to its full path.\n\nCommand:\n%s\n\nOutput:\n%s",
      tostring(code), cmd, (output or ""):sub(-1500))
  end
  return csv
end

local function read_note_events(csv)
  local notes = {}
  for line in io.lines(csv) do
    local s, e, p, v = line:match("^%s*([%d%.eE%-]+)%s*,%s*([%d%.eE%-]+)%s*,%s*([%d%.]+)%s*,%s*([%d%.eE%-]+)")
    if s then
      v = tonumber(v)
      if v <= 1 then v = v * 127 end
      notes[#notes + 1] = {
        t0 = tonumber(s), t1 = tonumber(e),
        pitch = round(tonumber(p)),
        vel = math.max(1, math.min(127, round(v))),
      }
    end
  end
  return notes
end

--------------------------------------------------------------------------------
-- Simplify for notation: quantize, readable durations, remove tiny rests
--------------------------------------------------------------------------------
local function simplify(raw)
  local notes = {}
  for _, n in ipairs(raw) do
    if n.q1 - n.q0 >= GRID * 0.5 then -- drop fragments shorter than half a grid step
      n.start = round(n.q0 / GRID) * GRID
      n.dur = snap_duration(n.q1 - n.q0)
      notes[#notes + 1] = n
    end
  end

  table.sort(notes, function(a, b)
    if a.start ~= b.start then return a.start < b.start end
    return a.vel > b.vel
  end)

  -- one note per onset in mono mode (keep loudest); no duplicate pitches otherwise
  local kept, seen = {}, {}
  for _, n in ipairs(notes) do
    local key = string.format("%.6f", n.start) .. (MONOPHONIC and "" or (":" .. n.pitch))
    if not seen[key] then
      seen[key] = true
      kept[#kept + 1] = n
    end
  end

  for i, n in ipairs(kept) do
    n.stop = n.start + n.dur
    local next_start
    for j = i + 1, #kept do
      if kept[j].start > n.start + 1e-9 then next_start = kept[j].start break end
    end
    if next_start then
      local gap = next_start - n.stop
      if gap > 1e-9 and gap <= FILL_GAPS_UP_TO + 1e-9 then n.stop = next_start end
      if MONOPHONIC and n.stop > next_start then n.stop = next_start end
    end
    if not MONOPHONIC then -- same pitch must not overlap itself
      for j = i + 1, #kept do
        if kept[j].pitch == n.pitch and kept[j].start > n.start then
          if n.stop > kept[j].start then n.stop = kept[j].start end
          break
        end
      end
    end
  end
  return kept
end

--------------------------------------------------------------------------------
-- Standard MIDI file writer (format 0, includes the project's tempo/time signature)
--------------------------------------------------------------------------------
local function vlq(n)
  local bytes = { n % 128 }
  n = n // 128
  while n > 0 do
    table.insert(bytes, 1, (n % 128) + 128)
    n = n // 128
  end
  return string.char(table.unpack(bytes))
end

local function write_midi(path, notes, name)
  local TPQ = 480
  local ev = {}
  local function add(qn, order, bytes)
    ev[#ev + 1] = { tick = round(qn * TPQ), order = order, bytes = bytes }
  end

  add(0, -1, "\255\3" .. vlq(#name) .. name)

  local last_tempo, last_sig
  local function tempo_at(t)
    local qn = r.TimeMap2_timeToQN(0, t)
    local us = round((r.TimeMap2_QNToTime(0, qn + 1) - r.TimeMap2_QNToTime(0, qn)) * 1000000)
    if us ~= last_tempo then
      add(qn, 0, "\255\81\3" .. string.pack(">I3", us))
      last_tempo = us
    end
    local num, den = r.TimeMap_GetTimeSigAtTime(0, t)
    local sig = num .. "/" .. den
    if sig ~= last_sig then
      add(qn, 0, "\255\88\4" .. string.char(num, round(math.log(den, 2)), 24, 8))
      last_sig = sig
    end
  end
  tempo_at(0)
  for i = 0, r.CountTempoTimeSigMarkers(0) - 1 do
    local _, t = r.GetTempoTimeSigMarker(0, i)
    tempo_at(t)
  end

  for _, n in ipairs(notes) do
    add(n.start, 2, string.char(0x90, n.pitch, n.vel))
    add(n.stop, 1, string.char(0x80, n.pitch, 0))
  end

  table.sort(ev, function(a, b)
    if a.tick ~= b.tick then return a.tick < b.tick end
    return a.order < b.order
  end)

  local data, last = {}, 0
  for _, e in ipairs(ev) do
    data[#data + 1] = vlq(e.tick - last) .. e.bytes
    last = e.tick
  end
  data[#data + 1] = vlq(0) .. "\255\47\0"
  local trk = table.concat(data)

  local f = io.open(path, "wb")
  if not f then return false end
  f:write("MThd", string.pack(">I4I2I2I2", 6, 0, 1, TPQ))
  f:write("MTrk", string.pack(">I4", #trk), trk)
  f:close()
  return true
end

--------------------------------------------------------------------------------
-- Main
--------------------------------------------------------------------------------
local function main()
  if r.CountSelectedTracks(0) ~= 1 then
    msg("Please select exactly ONE track (the audio track you want to transcribe).", TITLE .. " - error")
    return
  end

  local track = r.GetSelectedTrack(0, 0)
  local tidx = math.floor(r.GetMediaTrackInfo_Value(track, "IP_TRACKNUMBER")) -- 1-based
  local _, tname = r.GetSetMediaTrackInfo_String(track, "P_NAME", "", false)
  if tname == "" then tname = "Track " .. tidx end

  -- Collect the audio items of the track
  local items, skipped = {}, 0
  local min_pos, max_end = math.huge, -math.huge
  for i = 0, r.CountTrackMediaItems(track) - 1 do
    local item = r.GetTrackMediaItem(track, i)
    local take = r.GetActiveTake(item)
    if take and not r.TakeIsMIDI(take) and r.GetMediaItemInfo_Value(item, "B_MUTE") == 0 then
      local src = r.GetMediaItemTake_Source(take)
      local offs = r.GetMediaItemTakeInfo_Value(take, "D_STARTOFFS")
      local ok = true
      if r.GetMediaSourceType(src, "") == "SECTION" then
        local _, soffs, _, reversed = r.PCM_Source_GetSectionInfo(src)
        if reversed then ok = false end
        offs = offs + (soffs or 0)
        src = r.GetMediaSourceParent(src)
      end
      local file = src and r.GetMediaSourceFileName(src, "") or ""
      if ok and file ~= "" then
        local pos = r.GetMediaItemInfo_Value(item, "D_POSITION")
        local len = r.GetMediaItemInfo_Value(item, "D_LENGTH")
        items[#items + 1] = { file = file, pos = pos, len = len, offs = offs,
          rate = r.GetMediaItemTakeInfo_Value(take, "D_PLAYRATE") }
        min_pos = math.min(min_pos, pos)
        max_end = math.max(max_end, pos + len)
      else
        skipped = skipped + 1
      end
    end
  end
  if #items == 0 then
    msg("The selected track has no (unmuted) audio items to transcribe.", TITLE .. " - error")
    return
  end

  -- Run Basic Pitch once per audio file (REAPER is busy while this runs)
  local tmp_root = r.GetResourcePath() .. SEP .. "Data" .. SEP .. "AudioToMIDI_tmp" .. SEP .. os.time()
  local events, count = {}, 0
  for _, it in ipairs(items) do
    if not events[it.file] then
      count = count + 1
      local out_dir = tmp_root .. "_" .. count
      local csv, err = run_basic_pitch(it.file, out_dir)
      if not csv then msg(err, TITLE .. " - Basic Pitch error") return end
      events[it.file] = read_note_events(csv)
      os.remove(csv)
      os.remove(out_dir)
    end
  end

  -- Map detected notes (seconds inside the file) to project time, keep only what's inside each item
  local raw = {}
  for _, it in ipairs(items) do
    local item_end = it.pos + it.len
    for _, n in ipairs(events[it.file]) do
      local ps = it.pos + (n.t0 - it.offs) / it.rate
      local pe = it.pos + (n.t1 - it.offs) / it.rate
      if pe > it.pos and ps < item_end then
        ps, pe = math.max(ps, it.pos), math.min(pe, item_end)
        raw[#raw + 1] = { q0 = r.TimeMap2_timeToQN(0, ps), q1 = r.TimeMap2_timeToQN(0, pe),
          pitch = n.pitch, vel = n.vel }
      end
    end
  end

  local notes = simplify(raw)
  if #notes == 0 then
    msg("No notes were detected on this track.", TITLE)
    return
  end

  -- New track with instrument + one MIDI item
  r.Undo_BeginBlock()
  r.PreventUIRefresh(1)

  r.InsertTrackAtIndex(tidx, true) -- directly below the source track
  local mtrack = r.GetTrack(0, tidx)
  r.GetSetMediaTrackInfo_String(mtrack, "P_NAME", tname .. " (MIDI)", true)
  local fx_missing = INSTRUMENT ~= "" and r.TrackFX_AddByName(mtrack, INSTRUMENT, false, -1) < 0

  local first_q, last_q = math.huge, -math.huge
  for _, n in ipairs(notes) do
    first_q = math.min(first_q, n.start)
    last_q = math.max(last_q, n.stop)
  end
  local t0 = math.min(min_pos, r.TimeMap2_QNToTime(0, first_q))
  local t1 = math.max(max_end, r.TimeMap2_QNToTime(0, last_q))
  local mitem = r.CreateNewMIDIItemInProj(mtrack, t0, t1)
  local take = r.GetActiveTake(mitem)
  for _, n in ipairs(notes) do
    r.MIDI_InsertNote(take, false, false,
      r.MIDI_GetPPQPosFromProjQN(take, n.start), r.MIDI_GetPPQPosFromProjQN(take, n.stop),
      0, n.pitch, n.vel, true)
  end
  r.MIDI_Sort(take)
  r.SetOnlyTrackSelected(mtrack)

  r.PreventUIRefresh(-1)
  r.UpdateArrange()
  r.Undo_EndBlock("Audio to MIDI: " .. tname, -1)

  -- Export .mid next to the project
  local _, projfile = r.EnumProjects(-1, "")
  local projdir = (projfile ~= "" and projfile:match("^(.*)[\\/]")) or r.GetProjectPath("")
  local outdir = projdir .. SEP .. EXPORT_FOLDER
  r.RecursiveCreateDirectory(outdir, 0)
  local safe = tname:gsub('[\\/:%*%?"<>|]', "_")
  local midpath = outdir .. SEP .. safe .. ".mid"
  local written = write_midi(midpath, notes, tname)

  local lines = { string.format("Done: %d notes on track \"%s (MIDI)\".", #notes, tname) }
  lines[#lines + 1] = written and ("\nMIDI file for MuseScore:\n" .. midpath)
    or ("\nCould not write the MIDI file to:\n" .. midpath)
  if fx_missing then lines[#lines + 1] = "\nInstrument \"" .. INSTRUMENT .. "\" was not found; add one manually." end
  if skipped > 0 then lines[#lines + 1] = "\n" .. skipped .. " item(s) skipped (reversed or without a source file)." end
  msg(table.concat(lines, "\n"), TITLE)
end

main()
