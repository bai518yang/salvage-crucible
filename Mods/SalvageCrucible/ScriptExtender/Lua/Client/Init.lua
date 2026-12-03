-- SalvageCrucible P1b client init: F9 diagnostic window.
SC = SC or {}
SC.Client = SC.Client or {}

local win = nil

local function addLine(text)
    if not win then return end
    pcall(function()
        win:AddText(tostring(text))
    end)
end

local function readLines(path, keep)
    local out = {}
    local ok, content = pcall(Ext.IO.LoadFile, path)
    if not ok or type(content) ~= "string" or #content == 0 then
        return out
    end
    local lines = {}
    for line in content:gmatch("[^\r\n]+") do
        lines[#lines + 1] = line
    end
    local from = math.max(1, #lines - (keep or 14))
    for i = from, #lines do out[#out + 1] = lines[i] end
    return out
end

local function makeWindow()
    local title = SC.Text(SC.Loca.bag_name, "Salvage Crucible")
    win = Ext.IMGUI.NewWindow(title .. " " .. tostring(SC.BUILD))
    win.Open = false
    win.Closeable = true
    win.AlwaysAutoResize = true
    addLine("Salvage Crucible " .. tostring(SC.BUILD))
    addLine("F9 toggles this window")
    addLine("--- state ---")
    for _, line in ipairs(readLines("SalvageCrucible/p1_state.txt", 8)) do
        addLine(line)
    end
    addLine("--- log ---")
    for _, line in ipairs(readLines("SalvageCrucible/p1_log.txt", 14)) do
        addLine(line)
    end
end

local function toggle()
    if not win then pcall(makeWindow) end
    if win then win.Open = not win.Open end
end

-- 战斗记录句号（0.164.0 起）：引擎在豁免「来源」名后会用「。」句柄再补一个句号，
-- 而来源名本身已经带一个，显示成「生机共鸣（智力）。。」。把引擎单独使用的「。」文本
-- 覆盖成空串，只留来源名自带的那一个句号。已验证：其它记录行的句号来自各自模板，不受影响。
local function stripLogPeriod(tag)
    pcall(function()
        local ok = Ext.Loca.UpdateTranslatedString(
            "hbb326c05g483eg482dg99d5ge8c9476960fa", "")
        SC.Log("client: log period strip ok=" .. tostring(ok) .. " (" .. tostring(tag) .. ")")
    end)
end
stripLogPeriod("init")

pcall(function()
    Ext.Events.SessionLoaded:Subscribe(function()
        SC.Log("client SessionLoaded")
        pcall(stripLogPeriod, "session")
        pcall(makeWindow)
    end)
end)

pcall(function()
    Ext.Events.KeyInput:Subscribe(function(e)
        if e.Event ~= "KeyDown" or e.Repeat then return end
        if e.Key == 66 or e.Key == Ext.Enums.SDLScanCode.F9 then
            pcall(toggle)
        end
    end)
end)

SC.Log("P1b client init")

return SC.Client
