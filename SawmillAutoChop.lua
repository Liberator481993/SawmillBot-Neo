script_name('Sawmill AutoChop Neo')
script_author('Liberator')
script_version('0.2.0')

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
local selectedTab = imgui.new.int(0)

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

local function performHit(g)
    if st.hitBusy or not autoEnabled[0] then return end
    if type(g) ~= 'table' or g.my ~= 1 or g.cur ~= -1 then return end
    if type(g.start) ~= 'number' or type(g.width) ~= 'number'
        or type(g.speed) ~= 'number' or g.width <= 0 or g.speed <= 0 then
        st.lastError = 'Сервер прислал неполные данные этапа'
        return
    end

    local key = stageKey(g)
    if st.lastKey == key then return end
    st.hitBusy = true
    st.lastKey = key
    local target = math.floor(g.start + g.width / 2 + 0.5)
    local percent = math.floor((target - g.start) / g.width * 100 + 0.5)
    local travelMs = math.floor(target / g.speed + 0.5) * 75
    local calibrated = math.max(0, travelMs + timingOffset[0])

    lua_thread.create(function()
        local ok, err = pcall(function()
            -- Точная последовательность из оригинального hit(g):
            -- пауза 400 мс -> команда 90 -> расчётное движение -> команда 91.
            wait(400)
            if not running or not autoEnabled[0] then return end
            lumberBtn(90)

            wait(calibrated)
            if not running or not autoEnabled[0] then return end
            lumberBtn(91, tostring(target) .. ', ' .. tostring(percent))

            st.hits = st.hits + 1
            st.lastStage = g.stage
            log(('Этап %s: команда попадания отправлена'):format(tostring(g.stage or '?')))
        end)
        if not ok then
            st.lastError = tostring(err)
            st.lastKey = nil
            log('Ошибка обработки этапа: ' .. tostring(err))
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
                    log('Окно появилось — ожидаю состояние мини-игры')
                elseif not st.window and wasOpen then
                    st.game = nil
                    st.lastKey = nil
                    st.serial = st.serial + 1
                    log('Окно закрыто')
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
                if autoEnabled[0] and g.my == 1 and g.cur == -1 then
                    performHit(g)
                elseif g.my ~= 1 or g.cur ~= -1 then
                    st.lastKey = nil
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
        log(st.game and st.game.my == 1 and st.game.cur == -1
            and 'Авторубка включена — обрабатываю текущий этап'
            or 'Авторубка включена — ожидаю следующий этап')
        if st.game then performHit(st.game) end
    else
        log('Авторубка остановлена')
    end
end

local function uptime()
    local s = math.max(0, os.time() - st.startedAt)
    return ('%02d:%02d'):format(math.floor(s / 60), s % 60)
end

local function statusColor()
    if not autoEnabled[0] then return imgui.ImVec4(0.95, 0.39, 0.35, 1) end
    if st.window then return imgui.ImVec4(0.36, 0.91, 0.67, 1) end
    return imgui.ImVec4(0.96, 0.73, 0.37, 1)
end

imgui.OnInitialize(function()
    local style = imgui.GetStyle()
    style.WindowRounding = 18
    style.ChildRounding = 14
    style.FrameRounding = 10
    style.PopupRounding = 12
    style.ScrollbarRounding = 9
    style.GrabRounding = 9
    style.WindowBorderSize = 1
    style.FrameBorderSize = 0
    style.WindowPadding = imgui.ImVec2(15, 14)
    style.FramePadding = imgui.ImVec2(12, 9)
    style.ItemSpacing = imgui.ImVec2(9, 10)
    local c, col = style.Colors, imgui.Col
    c[col.WindowBg] = imgui.ImVec4(0.035, 0.055, 0.060, 0.985)
    c[col.ChildBg] = imgui.ImVec4(0.065, 0.090, 0.090, 0.98)
    c[col.PopupBg] = imgui.ImVec4(0.045, 0.065, 0.065, 1)
    c[col.Text] = imgui.ImVec4(0.92, 0.96, 0.93, 1)
    c[col.TextDisabled] = imgui.ImVec4(0.48, 0.59, 0.56, 1)
    c[col.Border] = imgui.ImVec4(0.19, 0.34, 0.29, 0.62)
    c[col.FrameBg] = imgui.ImVec4(0.10, 0.15, 0.14, 1)
    c[col.FrameBgHovered] = imgui.ImVec4(0.14, 0.23, 0.19, 1)
    c[col.FrameBgActive] = imgui.ImVec4(0.17, 0.29, 0.23, 1)
    c[col.Button] = imgui.ImVec4(0.12, 0.34, 0.25, 1)
    c[col.ButtonHovered] = imgui.ImVec4(0.17, 0.47, 0.33, 1)
    c[col.ButtonActive] = imgui.ImVec4(0.10, 0.28, 0.21, 1)
    c[col.Header] = imgui.ImVec4(0.12, 0.29, 0.23, 1)
    c[col.HeaderHovered] = imgui.ImVec4(0.17, 0.40, 0.30, 1)
    c[col.HeaderActive] = imgui.ImVec4(0.15, 0.35, 0.26, 1)
    c[col.CheckMark] = imgui.ImVec4(0.48, 0.96, 0.70, 1)
    c[col.SliderGrab] = imgui.ImVec4(0.28, 0.72, 0.50, 1)
    c[col.SliderGrabActive] = imgui.ImVec4(0.43, 0.92, 0.64, 1)
end)

imgui.OnFrame(function() return true end, function()
    local sw, sh = getScreenResolution()
    if menuOpen[0] then
        imgui.SetNextWindowSize(imgui.ImVec2(math.min(410, sw - 20), math.min(500, sh - 28)), imgui.Cond.FirstUseEver)
        imgui.SetNextWindowPos(imgui.ImVec2(sw / 2, sh / 2), imgui.Cond.FirstUseEver, imgui.ImVec2(0.5, 0.5))
        if imgui.Begin(u8('SAWMILL NEO  |  AUTO CHOP'), menuOpen) then
            -- Branded header
            imgui.BeginChild('saw_header', imgui.ImVec2(0, 76), true)
            imgui.TextColored(imgui.ImVec4(0.48, 0.94, 0.69, 1), u8('SAWMILL  /  NEO'))
            imgui.SameLine()
            imgui.TextDisabled('v0.2.0')
            imgui.Spacing()
            imgui.Text(u8('АВТОМАТИЧЕСКАЯ РУБКА'))
            imgui.TextDisabled(u8('Только мини-игра лесопилки'))
            imgui.EndChild()

            imgui.Spacing()
            if imgui.Button(u8('ОБЗОР'), imgui.ImVec2((imgui.GetWindowWidth() - 42) / 2, 34)) then selectedTab[0] = 0 end
            imgui.SameLine()
            if imgui.Button(u8('НАСТРОЙКИ'), imgui.ImVec2((imgui.GetWindowWidth() - 42) / 2, 34)) then selectedTab[0] = 1 end
            imgui.Spacing()

            if selectedTab[0] == 0 then
                imgui.BeginChild('saw_status', imgui.ImVec2(0, 106), true)
                imgui.TextDisabled(u8('ТЕКУЩИЙ СТАТУС'))
                imgui.Spacing()
                imgui.TextColored(statusColor(), autoEnabled[0]
                    and (st.window and u8('●  ИНТЕРФЕЙС ПИЛЕНИЯ ОТКРЫТ') or u8('●  ОЖИДАНИЕ ЛЕСОПИЛКИ'))
                    or u8('●  АВТОРУБКА ПРИОСТАНОВЛЕНА'))
                imgui.Spacing()
                imgui.TextDisabled(u8(st.lastAction))
                imgui.EndChild()

                imgui.Spacing()
                imgui.BeginChild('saw_stats', imgui.ImVec2(0, 78), true)
                imgui.Columns(2, 'saw_stats_columns', false)
                imgui.TextDisabled(u8('ПОПАДАНИЯ'))
                imgui.TextColored(imgui.ImVec4(0.48, 0.94, 0.69, 1), tostring(st.hits))
                imgui.NextColumn()
                imgui.TextDisabled(u8('ВРЕМЯ РАБОТЫ'))
                imgui.Text(uptime())
                imgui.Columns(1)
                imgui.EndChild()

                imgui.Spacing()
                if autoEnabled[0] then
                    if imgui.Button(u8('Ⅱ   ОСТАНОВИТЬ АВТОРУБКУ'), imgui.ImVec2(-1, 44)) then toggleAuto() end
                else
                    if imgui.Button(u8('▶   ЗАПУСТИТЬ АВТОРУБКУ'), imgui.ImVec2(-1, 44)) then toggleAuto() end
                end
                imgui.Spacing()
                imgui.TextDisabled(u8('Скрипт сам запускает действие и рассчитывает момент попадания.'))
                if st.lastError ~= '' then
                    imgui.TextColored(imgui.ImVec4(1, 0.40, 0.34, 1), u8(st.lastError))
                end
            else
                imgui.BeginChild('saw_settings', imgui.ImVec2(0, 238), true)
                imgui.TextDisabled(u8('КАЛИБРОВКА ПОПАДАНИЯ'))
                imgui.Spacing()
                imgui.Text(u8('Смещение задержки'))
                imgui.TextDisabled(u8('Подстройка под отклик устройства'))
                imgui.PushItemWidth(-1)
                imgui.SliderInt(u8('##timing_offset'), timingOffset, -150, 150, '%d ms')
                imgui.PopItemWidth()
                imgui.Spacing()
                imgui.TextDisabled(u8('Начни с 0 ms. Если удар проходит раньше или позже зоны, меняй значение небольшими шагами.'))
                imgui.Spacing()
                imgui.Separator()
                imgui.TextDisabled(u8('СОСТАВ СБОРКИ'))
                imgui.Text(u8('✓ Автоматическое пиление'))
                imgui.Text(u8('✓ Расчёт случайной целевой зоны'))
                imgui.Text(u8('✓ Управление запуском и остановкой'))
                imgui.TextDisabled(u8('Поиск деревьев, перемещение и доставка отключены.'))
                imgui.EndChild()
            end
        end
        imgui.End()
    elseif showFloating[0] then
        imgui.SetNextWindowSize(imgui.ImVec2(156, 46), imgui.Cond.Always)
        imgui.SetNextWindowPos(imgui.ImVec2(sw - 172, sh * 0.42), imgui.Cond.FirstUseEver)
        imgui.Begin('##saw_floating_button', nil,
            bit.bor(imgui.WindowFlags.NoTitleBar, imgui.WindowFlags.NoResize,
                imgui.WindowFlags.NoScrollbar, imgui.WindowFlags.NoCollapse))
        if imgui.Button(u8(autoEnabled[0] and 'SAW  •  ACTIVE' or 'SAW  •  PAUSED'), imgui.ImVec2(-1, 31)) then
            menuOpen[0] = true
        end
        imgui.End()
    end
end)

sampRegisterChatCommand('saw', function()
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
