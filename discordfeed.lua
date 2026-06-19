addon.name    = 'discordfeed';
addon.author  = 'HuntPartner';
addon.version = '1.1.0';
addon.desc    = 'Shows Discord linkshell-channel chat in-game by polling a FFXI Jarvis relay endpoint.';

require('common');
local imgui = require('imgui');
local settings = require('settings');
local chat = require('chat');

-- Non-blocking HTTP(S) client (same lib yellfeed/tycoon use).
local nbr = require('nonBlockingRequests');

------------------------------------------------------------
-- Settings
------------------------------------------------------------
local default_settings = T{
    -- Comma-separated list of relay hosts. The addon tries them in order and
    -- fails over to the next one if a host is unreachable, so several admins can
    -- each host an endpoint and users stay connected as long as one is online.
    -- A host may be "ip:port", "host:port", or a full "https://name" URL.
    hosts         = '127.0.0.1:3007',
    poll_interval = 3,          -- seconds between polls
    echo_chat     = { true },   -- print new Discord messages into the game log
    visible       = { true },   -- show the ImGui window
    show_times    = { true },   -- prefix each message with its Discord time (local)
    opacity       = { 0.85 },   -- window background transparency
    max_messages  = 100,        -- messages to keep in the window buffer
    window_width  = 420,
    window_height = 300,
};

local cfg = settings.load(default_settings);

------------------------------------------------------------
-- State
------------------------------------------------------------
local messages   = {};      -- { author=, content=, seq= }
local last_seq   = 0;       -- highest seq watermark we've consumed
local primed     = false;   -- first response just sets the watermark (no spam)
local last_poll  = 0;
local is_polling = false;
local poll_error = nil;
local host_list  = {};      -- parsed from cfg.hosts
local host_index = 1;       -- current host being used (for failover)
local auto_scroll = true;
local feed_label  = 'Discord'; -- chat tag / window title, set from the relay's GUILD line

local colors = {
    author = { 0.45, 0.78, 1.0, 1.0 },  -- discord-ish blue
    text   = { 1.0, 1.0, 1.0, 1.0 },
    sys    = { 0.6, 0.6, 0.6, 1.0 },
    err    = { 1.0, 0.5, 0.5, 1.0 },
};

------------------------------------------------------------
-- Helpers
------------------------------------------------------------
local function trim(s)
    return (s:gsub('^%s*(.-)%s*$', '%1'));
end

-- Split the configured host string into a clean list.
local function parse_hosts()
    host_list = {};
    for part in tostring(cfg.hosts or ''):gmatch('[^,]+') do
        local h = trim(part);
        if #h > 0 then table.insert(host_list, h); end
    end
    if #host_list == 0 then host_list = { '127.0.0.1:3007' }; end
    if host_index > #host_list then host_index = 1; end
end

-- Build a full URL for the current host + the /chat endpoint.
local function build_url(host)
    local base = host;
    if not base:match('^https?://') then
        base = 'http://' .. base;
    end
    base = base:gsub('/+$', '');
    return string.format('%s/chat?after=%d', base, last_seq);
end

-- Reset the feed (e.g. after the host list changes).
local function reset_feed()
    last_seq = 0;
    primed = false;
    poll_error = nil;
end

------------------------------------------------------------
-- Parse relay response
--   LAST=<maxSeq>
--   <seq>\t<author>\t<ts>\t<content>   (content has literal "\n" for newlines)
-- Older relays omit <ts> and send <seq>\t<author>\t<content>; both are handled.
------------------------------------------------------------
local function parse_response(body)
    local result = { last = nil, guild = nil, items = {} };
    for line in body:gmatch('[^\n]+') do
        local last = line:match('^LAST=(%d+)$');
        local guild = line:match('^GUILD=(.+)$');
        if last then
            result.last = tonumber(last);
        elseif guild then
            result.guild = guild;
        else
            -- New format: seq, author, ts, content (content is tab-free, so a
            -- digit field between author and content is unambiguously the ts).
            local seq, author, ts, content = line:match('^(%d+)\t([^\t]*)\t(%d+)\t(.*)$');
            if not seq then
                -- Fall back to the older timestamp-less format.
                seq, author, content = line:match('^(%d+)\t([^\t]*)\t(.*)$');
                ts = nil;
            end
            if seq then
                content = content:gsub('\\n', '\n');
                table.insert(result.items, {
                    seq = tonumber(seq),
                    author = author,
                    content = content,
                    ts = ts and tonumber(ts) or nil,
                });
            end
        end
    end
    return result;
end

------------------------------------------------------------
-- HTTP callback
------------------------------------------------------------
local function on_response(body, err, status_code)
    is_polling = false;

    if err or not body then
        poll_error = tostring(err or 'no response');
        -- Advance to the next host for the following poll (failover).
        if #host_list > 1 then
            host_index = (host_index % #host_list) + 1;
        end
        return;
    end

    if status_code and status_code ~= 200 then
        poll_error = string.format('HTTP %d', status_code);
        if #host_list > 1 then
            host_index = (host_index % #host_list) + 1;
        end
        return;
    end

    poll_error = nil;
    local parsed = parse_response(body);

    -- Label the feed with the Discord server name if the relay provided one.
    if parsed.guild and #parsed.guild > 0 then
        feed_label = parsed.guild;
    end

    -- Detect a relay restart: the bot's message counter resets to a low number,
    -- so if the server's max seq is below our watermark, our watermark is stale
    -- and we'd skip every "new" message. Reset and re-fetch from the start on
    -- the next poll (priming repopulates the window without spamming chat).
    if parsed.last ~= nil and parsed.last < last_seq then
        last_seq = 0;
        primed = false;
        return;
    end

    -- Sort new items by seq ascending.
    table.sort(parsed.items, function(a, b) return a.seq < b.seq; end);

    for _, item in ipairs(parsed.items) do
        if item.seq > last_seq then
            table.insert(messages, item);
            -- Only echo to the game log after the first (priming) poll, so we
            -- don't dump the entire backlog into chat on load.
            if primed and cfg.echo_chat[1] then
                local stamp = (cfg.show_times[1] and item.ts)
                    and ('[' .. os.date('%H:%M', item.ts) .. '] ') or '';
                local line = chat.header(feed_label)
                    :append(chat.message(stamp))
                    :append(chat.color1(53, item.author))
                    :append(chat.message(': ' .. item.content));
                print(line);
            end
            auto_scroll = true;
        end
    end

    if parsed.last and parsed.last > last_seq then
        last_seq = parsed.last;
    end
    primed = true;

    -- Trim buffer.
    while #messages > cfg.max_messages do
        table.remove(messages, 1);
    end
end

------------------------------------------------------------
-- Poll
------------------------------------------------------------
local function poll()
    if is_polling then return; end
    if #host_list == 0 then parse_hosts(); end
    is_polling = true;

    local host = host_list[host_index] or host_list[1];
    nbr.get(build_url(host), { ['Accept'] = 'text/plain' }, on_response);
end

------------------------------------------------------------
-- Lifecycle
------------------------------------------------------------
ashita.events.register('load', 'discordfeed_load', function()
    parse_hosts();
    print(chat.header('discordfeed'):append(chat.message(
        'Loaded. Polling ' .. #host_list .. ' host(s) every ' .. cfg.poll_interval .. 's.')));
    print(chat.header('discordfeed'):append(chat.message(
        'Commands: /df show|hide|on|off|times|host <list>|interval <sec>|clear|status')));
    last_poll = os.clock();
    poll();
end);

ashita.events.register('unload', 'discordfeed_unload', function()
    settings.save();
end);

------------------------------------------------------------
-- Commands
------------------------------------------------------------
ashita.events.register('command', 'discordfeed_command', function(e)
    local args = e.command:args();
    if #args == 0 or args[1]:lower() ~= '/df' then return; end
    e.blocked = true;

    local sub = (args[2] or ''):lower();

    if sub == 'show' then
        cfg.visible[1] = true;
    elseif sub == 'hide' then
        cfg.visible[1] = false;
    elseif sub == 'toggle' then
        cfg.visible[1] = not cfg.visible[1];
    elseif sub == 'on' then
        cfg.echo_chat[1] = true;
        print(chat.header('discordfeed'):append(chat.message('Chat echo enabled.')));
    elseif sub == 'off' then
        cfg.echo_chat[1] = false;
        print(chat.header('discordfeed'):append(chat.message('Chat echo disabled.')));
    elseif sub == 'times' then
        cfg.show_times[1] = not cfg.show_times[1];
        print(chat.header('discordfeed'):append(chat.message(
            'Timestamps ' .. (cfg.show_times[1] and 'enabled.' or 'disabled.'))));
    elseif sub == 'host' then
        local rest = '';
        for i = 3, #args do rest = rest .. (i > 3 and ' ' or '') .. args[i]; end
        rest = trim(rest);
        if #rest > 0 then
            cfg.hosts = rest;
            parse_hosts();
            host_index = 1;
            reset_feed();
            print(chat.header('discordfeed'):append(chat.message(
                'Hosts set to: ' .. cfg.hosts .. ' (' .. #host_list .. ' host(s)).')));
            poll();
        else
            print(chat.header('discordfeed'):append(chat.message('Current hosts: ' .. cfg.hosts)));
        end
    elseif sub == 'interval' then
        local n = tonumber(args[3]);
        if n and n >= 1 and n <= 60 then
            cfg.poll_interval = n;
            print(chat.header('discordfeed'):append(chat.message('Poll interval set to ' .. n .. 's.')));
        else
            print(chat.header('discordfeed'):append(chat.message('Usage: /df interval <1-60>')));
        end
    elseif sub == 'clear' then
        messages = {};
    elseif sub == 'status' then
        local h = host_list[host_index] or '?';
        print(chat.header('discordfeed'):append(chat.message(string.format(
            'Active host: %s | seq=%d | echo=%s | %s',
            h, last_seq, tostring(cfg.echo_chat[1]),
            poll_error and ('ERROR: ' .. poll_error) or 'ok'))));
    else
        print(chat.header('discordfeed'):append(chat.message(
            'Commands: show, hide, toggle, on, off, times, host <list>, interval <sec>, clear, status')));
    end

    settings.save();
end);

------------------------------------------------------------
-- Render + periodic poll
------------------------------------------------------------
ashita.events.register('d3d_present', 'discordfeed_render', function()
    -- Advance in-flight HTTP requests.
    nbr.processAll();

    local now = os.clock();
    if now - last_poll >= cfg.poll_interval then
        last_poll = now;
        poll();
    end

    if not cfg.visible[1] then return; end

    local alpha = cfg.opacity[1] or 0.85;
    imgui.PushStyleColor(ImGuiCol_WindowBg, { 0.06, 0.06, 0.07, alpha });
    imgui.PushStyleColor(ImGuiCol_ChildBg, { 0.03, 0.03, 0.04, alpha * 0.6 });

    imgui.SetNextWindowSize({ cfg.window_width, cfg.window_height }, ImGuiCond_FirstUseEver);
    if imgui.Begin(feed_label .. ' Feed##discordfeed', cfg.visible) then
        if poll_error then
            imgui.TextColored(colors.err, '[offline: ' .. poll_error .. ']');
        else
            imgui.TextColored(colors.sys, string.format('%d msg | host %d/%d',
                #messages, host_index, math.max(#host_list, 1)));
        end
        imgui.Separator();

        imgui.BeginChild('df_scroll', { 0, -1 }, false);
        for _, m in ipairs(messages) do
            if cfg.show_times[1] and m.ts then
                imgui.TextColored(colors.sys, os.date('%H:%M', m.ts));
                imgui.SameLine(0, 4);
            end
            imgui.TextColored(colors.author, m.author);
            imgui.SameLine(0, 4);
            imgui.PushTextWrapPos(0);
            imgui.TextColored(colors.text, m.content);
            imgui.PopTextWrapPos();
        end
        if auto_scroll then
            imgui.SetScrollHereY(1.0);
            auto_scroll = false;
        end
        imgui.EndChild();
    end
    imgui.End();

    imgui.PopStyleColor(2);
end);
