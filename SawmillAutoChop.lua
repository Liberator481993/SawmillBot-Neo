script_name('Sawmill AutoChop Neo')
script_author('Liberator')
script_version('0.1.0')

-- Автопиление без поиска деревьев, перемещения, тележек и прочих модулей.
-- Использует события интерфейса лесопилки и механику попадания из SawmillBot Neo.

local sampev = require('samp.events')
local imgui = require('mimgui')
local encoding = require('encoding')
encoding.default = 'CP1251'
local u8 = function(s) return s end
local bit = require('bit')

local IFACE_LUMBER = 8
local running = true
local menuOpen = imgui.new.bool(false)
local autoEnabled = imgui.new.bool(true)
local showFloating = imgui.new.bool(true)
local timingOffset = imgui.new.int(0)

local st = {
    window = false,
    game = nil,
    hitBusy = false,
    lastKey = nil,
    serial = 0,
    hits = 0,
    misses = 0,
    lastAction = 'Ожидание интерфейса пиления',
    lastError = '',
    startedAt = os.time(),
    lastStage = nil
}

local function log(s)
    st.lastAction = tostring(s)
    if type(print) == 'function' then print('[AutoChop] '..tostring(s)) end
end

local function sendUI(iface, a, b, str)
    str = str or ''
    local bs = raknetNewBitStream()
    raknetBitStreamWriteInt8(bs, 220)
    raknetBitStreamWriteInt8(bs, 63)
    raknetBitStreamWriteInt8(bs, iface)
    raknetBitStreamWriteInt32(bs, a)
    raknetBitStreamWriteInt32(bs, b)
    raknetBitStreamWriteInt16(bs, #str)
    if #str > 0 then raknetBitStreamWriteString(bs, str) end
    raknetSendBitStreamEx(bs, 1, 7, 1)
    raknetDeleteBitStream(bs)
end

local function lumberBtn(id, str)
    sendUI(IFACE_LUMBER, id, id, str)
end

local function parseNumber(text, key)
    local v = text:match('"' .. key .. '":%s*"?(%-?%d+)')
    return tonumber(v)
end

local function stageKey(g)
    return table.concat({
        tostring(g.stage or '?'), tostring(g.start or '?'),
        tostring(g.width or '?'), tostring(g.speed or '?')
    }, ':')
end

local function performHit(g, serial)
    if st.hitBusy or not autoEnabled[0] or not st.window then return end
    if type(g.start) ~= 'number' or type(g.width) ~= 'number'
        or type(g.speed) ~= 'number' or g.width <= 0 or g.speed <= 0 then
        st.lastError = 'Некорректные данные мини-игры'
        return
    end

    local key = stageKey(g)
    if st.lastKey == key then return end
    st.hitBusy = true
    st.lastKey = key

    lua_thread.create(function()
        local ok, err = pcall(function()
            -- Центр случайной целевой зоны — рассчитывается заново на каждом этапе.
            local target = math.floor(g.start + g.width / 2 + 0.5)
            local percent = math.floor((target - g.start) / g.width * 100 + 0.5)
            -- Последовательность и базовая задержка сохранены из проверенной
            -- механики исходного бота: открыть/запустить индикатор, затем отправить позицию.
            wait(400)
            if not running or not autoEnabled[0] or not st.window then return end
            lumberBtn(90)

            local travelMs = math.floor(target / g.speed * 75 + 0.5)
            local calibrated = math.max(0, travelMs + timingOffset[0])
            wait(calibrated)
            if not running or not autoEnabled[0] or not st.window then return end

            lumberBtn(91, tostring(target) .. ', ' .. tostring(percent))
            st.hits = st.hits + 1
            st.lastStage = g.stage
            log(('Этап %s: отправлено попадание в центр зоны'):format(tostring(g.stage or '?')))
        end)
        if not ok then
            st.lastError = tostring(err)
            log('Ошибка обработки этапа')
        end
        st.hitBusy = false
    end)
end

addEventHandler('onReceivePacket', function(id, bs)
    if id ~= 220 then return end
    local oldOffset = raknetBitStreamGetReadOffset(bs)
    raknetBitStreamResetReadPointer(bs)
    raknetBitStreamIgnoreBits(bs, 8)
    if raknetBitStreamReadInt8(bs) == 84 then
        local iface = raknetBitStreamReadInt8(bs) % 256
        local ev = raknetBitStreamReadInt8(bs) % 256
        local len = raknetBitStreamReadInt16(bs) % 65536
        local flag = raknetBitStreamReadInt8(bs)
        if iface == IFACE_LUMBER and (ev == 90 or ev == 91) then
            local payload
            if flag == 1 then
                payload = raknetBitStreamDecodeString(bs, 8192)
            else
                payload = raknetBitStreamReadString(bs, len)
            end
            payload = tostring(payload or '')
            if ev == 90 then
                local wasOpen = st.window
                st.window = payload == '1'
                if st.window and not wasOpen then
                    st.game = nil
                    st.lastKey = nil
                    st.serial = st.serial + 1
                    log('Интерфейс пиления открыт')
                    if autoEnabled[0] then
                        lua_thread.create(function()
                            wait(200)
                            if running and st.window then lumberBtn(92) end
                        end)
                    end
                elseif not st.window and wasOpen then
                    st.game = nil
                    st.lastKey = nil
                    st.serial = st.serial + 1
                    log('Интерфейс пиления закрыт')
                end
            elseif ev == 91 then
                local g = {
                    start = parseNumber(payload, 'start'),
                    width = parseNumber(payload, 'width'),
                    speed = parseNumber(payload, 'speed'),
                    my = parseNumber(payload, 'isMyState'),
                    cur = parseNumber(payload, 'currentPosition'),
                    stage = parseNumber(payload, 'stage'),
                    total = parseNumber(payload, 'stageTotal')
                }
                st.game = g
                st.serial = st.serial + 1
                if st.window and autoEnabled[0] and g.my == 1 and g.cur == -1 then
                    performHit(g, st.serial)
                end
            end
        end
    end
    raknetBitStreamSetReadOffset(bs, oldOffset)
end)

function sampev.onShowDialog(id)
    -- Скрипт не вмешивается в диалоги аренды/доставки: только интерфейс мини-игры.
end

local function toggleAuto()
    autoEnabled[0] = not autoEnabled[0]
    if autoEnabled[0] then
        st.lastKey = nil
        log(st.window and 'Авторубка включена' or 'Авторубка включена — жду интерфейс')
        if st.window then
            lua_thread.create(function() wait(150); if running and st.window then lumberBtn(92) end end)
        end
    else
        log('Авторубка остановлена')
    end
end

local function uptime()
    local s = math.max(0, os.time() - st.startedAt)
    return ('%02d:%02d'):format(math.floor(s / 60), s % 60)
end

local function statusColor()
    if not autoEnabled[0] then return imgui.ImVec4(0.95, 0.42, 0.35, 1) end
    if st.window then return imgui.ImVec4(0.40, 0.88, 0.62, 1) end
    return imgui.ImVec4(0.95, 0.72, 0.35, 1)
end

imgui.OnInitialize(function()
    local style = imgui.GetStyle()
    style.WindowRounding = 16
    style.ChildRounding = 12
    style.FrameRounding = 9
    style.PopupRounding = 10
    style.ScrollbarRounding = 8
    style.GrabRounding = 8
    style.WindowBorderSize = 0
    style.FrameBorderSize = 0
    style.WindowPadding = imgui.ImVec2(16, 14)
    style.FramePadding = imgui.ImVec2(12, 8)
    style.ItemSpacing = imgui.ImVec2(8, 9)
    local c, col = style.Colors, imgui.Col
    c[col.WindowBg] = imgui.ImVec4(0.055, 0.065, 0.075, 0.98)
    c[col.ChildBg] = imgui.ImVec4(0.085, 0.095, 0.105, 0.96)
    c[col.PopupBg] = imgui.ImVec4(0.075, 0.085, 0.095, 1)
    c[col.Text] = imgui.ImVec4(0.94, 0.95, 0.93, 1)
    c[col.TextDisabled] = imgui.ImVec4(0.55, 0.59, 0.58, 1)
    c[col.Border] = imgui.ImVec4(0.24, 0.28, 0.26, 0.45)
    c[col.FrameBg] = imgui.ImVec4(0.13, 0.15, 0.15, 1)
    c[col.FrameBgHovered] = imgui.ImVec4(0.19, 0.23, 0.20, 1)
    c[col.FrameBgActive] = imgui.ImVec4(0.22, 0.29, 0.23, 1)
    c[col.Button] = imgui.ImVec4(0.20, 0.34, 0.25, 1)
    c[col.ButtonHovered] = imgui.ImVec4(0.27, 0.46, 0.32, 1)
    c[col.ButtonActive] = imgui.ImVec4(0.15, 0.29, 0.20, 1)
    c[col.Header] = imgui.ImVec4(0.17, 0.29, 0.21, 1)
    c[col.HeaderHovered] = imgui.ImVec4(0.23, 0.39, 0.28, 1)
    c[col.HeaderActive] = imgui.ImVec4(0.20, 0.34, 0.24, 1)
    c[col.CheckMark] = imgui.ImVec4(0.55, 0.91, 0.64, 1)
    c[col.SliderGrab] = imgui.ImVec4(0.48, 0.79, 0.54, 1)
    c[col.SliderGrabActive] = imgui.ImVec4(0.63, 0.94, 0.68, 1)
end)

imgui.OnFrame(function() return true end, function()
    local sw, sh = getScreenResolution()
    if menuOpen[0] then
        imgui.SetNextWindowSize(imgui.ImVec2(math.min(430, sw - 24), math.min(520, sh - 36)), imgui.Cond.FirstUseEver)
        imgui.SetNextWindowPos(imgui.ImVec2(sw / 2, sh / 2), imgui.Cond.FirstUseEver, imgui.ImVec2(0.5, 0.5))
        if imgui.Begin(u8('AUTO CHOP  |  NEO'), menuOpen) then
            imgui.TextColored(imgui.ImVec4(0.72, 0.88, 0.73, 1), u8('ТОЛЬКО АВТОМАТИЧЕСКОЕ ПИЛЕНИЕ'))
            imgui.SameLine()
            imgui.TextDisabled('v0.1.0')
            imgui.Separator()

            imgui.BeginChild('status_card', imgui.ImVec2(0, 92), true)
            imgui.TextDisabled(u8('СОСТОЯНИЕ'))
            imgui.TextColored(statusColor(), autoEnabled[0] and (st.window and u8('ИНТЕРФЕЙС ОТКРЫТ') or u8('ОЖИДАНИЕ ИНТЕРФЕЙСА')) or u8('ОСТАНОВЛЕНО'))
            imgui.TextDisabled(u8(st.lastAction))
            imgui.EndChild()

            imgui.Spacing()
            imgui.BeginChild('stats_card', imgui.ImVec2(0, 74), true)
            imgui.Columns(2, 'stats_cols', false)
            imgui.TextDisabled(u8('ПОПАДАНИЯ'))
            imgui.Text(tostring(st.hits))
            imgui.NextColumn()
            imgui.TextDisabled(u8('РАБОТАЕТ'))
            imgui.Text(uptime())
            imgui.Columns(1)
            imgui.EndChild()

            imgui.Spacing()
            if autoEnabled[0] then
                if imgui.Button(u8('ОСТАНОВИТЬ АВТОРУБКУ'), imgui.ImVec2(-1, 42)) then toggleAuto() end
            else
                if imgui.Button(u8('ВКЛЮЧИТЬ АВТОРУБКУ'), imgui.ImVec2(-1, 42)) then toggleAuto() end
            end

            imgui.Spacing()
            imgui.Text(u8('ТОЧНОСТЬ ПОПАДАНИЯ'))
            imgui.TextDisabled(u8('Коррекция задержки под отклик устройства'))
            imgui.PushItemWidth(-1)
            imgui.SliderInt(u8('##timing'), timingOffset, -150, 150, '%d ms')
            imgui.PopItemWidth()
            imgui.TextDisabled(u8('Начни с 0 ms. Меняй значение только по результатам теста.'))

            imgui.Spacing()
            imgui.Separator()
            imgui.TextDisabled(u8('Скрипт реагирует только на данные мини-игры лесопилки.'))
            imgui.TextDisabled(u8('Поиск деревьев, ходьба и доставка отключены.'))
            if st.lastError ~= '' then
                imgui.TextColored(imgui.ImVec4(1, 0.42, 0.35, 1), u8(st.lastError))
            end
        end
        imgui.End()
    elseif showFloating[0] then
        imgui.SetNextWindowSize(imgui.ImVec2(168, 48), imgui.Cond.Always)
        imgui.SetNextWindowPos(imgui.ImVec2(sw - 184, sh * 0.42), imgui.Cond.FirstUseEver)
        imgui.Begin('##autochop_float', nil,
            bit.bor(imgui.WindowFlags.NoTitleBar, imgui.WindowFlags.NoResize,
                imgui.WindowFlags.NoScrollbar, imgui.WindowFlags.NoCollapse))
        if imgui.Button(u8(autoEnabled[0] and 'SAW  •  AUTO CHOP' or 'SAW  •  PAUSED'), imgui.ImVec2(-1, 32)) then
            menuOpen[0] = true
        end
        imgui.End()
    end
end)

sampRegisterChatCommand('autochop', function()
    menuOpen[0] = not menuOpen[0]
end)

lua_thread.create(function()
    wait(1200)
    log('Скрипт загружен. Авторубка активна, жду открытия интерфейса.')
    while running do wait(1000) end
end)

function onScriptTerminate(script, quitGame)
    if script == thisScript() then
        running = false
        autoEnabled[0] = false
    end
end
