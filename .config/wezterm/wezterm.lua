local wezterm = require "wezterm"
local config = wezterm.config_builder()

-- Kitty Keyboard Protocolを利用可能にする。
-- Lem側がKKPを有効化すると、Cmd/Option/Shiftなどの修飾キーを区別して受け取れる。
config.enable_kitty_keyboard = true

-- 左右のOptionを特殊文字に合成せず、修飾キーとして扱う。
config.send_composed_key_when_left_alt_is_pressed = false
config.send_composed_key_when_right_alt_is_pressed = false

-- 選択状態は Emacs と共有し、ファイルの変更を検知して配色を再読み込みする。
-- 未選択・未対応の名前の場合は、従来の Retro Hacker Blue を使用する。
local themes = require "themes"
local smart_copy = require "modules.smart_copy"
local theme_file = wezterm.home_dir .. "/.config/retro-theme"
wezterm.add_to_config_reload_watch_list(theme_file)

local selected_theme = "retro-hacker-blue"
local file = io.open(theme_file, "r")
if file then
  selected_theme = (file:read("*l") or ""):match("^%s*(.-)%s*$")
  file:close()
else
  -- 初回からファイル監視を確実に行えるよう、未作成なら既定値を書き込む。
  -- 設定の再評価時にも、既存の選択は上書きしない。
  local initial = io.open(theme_file, "w")
  if initial then
    initial:write("retro-hacker-blue\n")
    initial:close()
  end
end

-- 旧名で保存された選択も、新しいテーマ名として扱う。
if selected_theme == "retro-one-dark" then
  selected_theme = "one-dark-blue"
end

-- Emacs と共有する選択は維持し、WezTerm だけ試す場合はローカル指定を優先する。
-- ファイルを削除するか空にすると、共有テーマの選択に戻る。
local wezterm_theme_file = wezterm.home_dir .. "/.config/wezterm-local/theme"
wezterm.add_to_config_reload_watch_list(wezterm_theme_file)
local override_file = io.open(wezterm_theme_file, "r")
if override_file then
  local override_name = (override_file:read("*l") or ""):match("^%s*(.-)%s*$")
  override_file:close()
  if override_name ~= "" then
    if override_name == "default" or themes[override_name] then
      selected_theme = override_name
    else
      wezterm.log_warn("Unknown WezTerm theme: " .. override_name)
    end
  end
end

-- default では色を指定せず、WezTerm 本来の配色を使用する。
local use_default_colors = selected_theme == "default"
local colors
if not use_default_colors then
  colors = themes[selected_theme] or themes["retro-hacker-blue"]
  config.colors = colors

  -- macOS のタイトルバーを端末の背景に馴染ませる。
  config.window_frame = {
    active_titlebar_bg = colors.background,
    inactive_titlebar_bg = colors.background,
    active_titlebar_border_bottom = colors.background,
    inactive_titlebar_border_bottom = colors.background,
  }
end

-- 四隅のパディングをなすく
config.window_padding = {
  left = 0,
  right = 0,
  top = 0,
  bottom = 0,
}

-- タブは四角形で、端末のフォントサイズを使用する。
config.use_fancy_tab_bar = false
config.tab_bar_at_bottom = true
config.hide_tab_bar_if_only_one_tab = true
config.tab_max_width = 32

-- タブの追加ボタン・閉じるボタン・番号を表示しない。
config.show_new_tab_button_in_tab_bar = false
config.show_close_tab_button_in_tabs = false
config.show_tab_index_in_tab_bar = false

-- 両方のタブを四角形にし、Emacsの各モードラインと背景色・文字色を揃える。
wezterm.on("format-tab-title", function(tab, _, _, _, _, max_width)
  local title = tab.tab_title

  if not title or title == "" then
    title = tab.active_pane.title
  end

  if not title or title == "" then
    local process_name = tab.active_pane.foreground_process_name

    if process_name and process_name ~= "" then
      title = process_name:match("([^/]+)$") or process_name
    else
      title = "shell"
    end
  end

  -- 標準配色ではタブの文字列だけを返し、色は WezTerm に任せる。
  if use_default_colors then
    return wezterm.truncate_right(title, max_width)
  end

  local tab_colors = colors.tab_bar
  local tab_bar_transparent = tab_colors.background
  local tab_color = tab.is_active and tab_colors.active_tab or tab_colors.inactive_tab
  local tab_background = tab_color.bg_color
  local tab_foreground = tab_color.fg_color
  local intensity = tab.is_active and "Bold" or "Normal"
  title = wezterm.truncate_right(title, math.max(1, max_width - 5))

  return {
    { Background = { Color = tab_bar_transparent } },
    { Text = " " },
    { Background = { Color = tab_background } },
    { Foreground = { Color = tab_foreground } },
    { Attribute = { Intensity = intensity } },
    { Text = "  " .. title .. "  " },
    { Background = { Color = tab_bar_transparent } },
  }
end)

-- Nightly 限定: macOS 標準タイトルバーを残し、背景色をターミナルと揃える。
config.window_decorations = "TITLE|RESIZE|MACOS_USE_BACKGROUND_COLOR_AS_TITLEBAR_COLOR"

-- Workspace 名をタイトルバーに表示する。
wezterm.on("format-window-title", function()
  return wezterm.mux.get_active_workspace()
end)

-- 端末Emacs用のスクロール量転送。
-- 通常のホイールで実測デルタを転送する。換算とCSI形式は試験時と同じ。
-- マウス通知中、かつローカルのEmacsが前面にある場合だけ専用入力を送る。
-- 注意: mouse_reporting=true は他のマウス対応TUIのホイールも捕捉するため、
-- Emacs以外のTUIでは通常のホイール操作が届かなくなる可能性がある。
-- 独自CSI 0;902;方向;行数~ はEmacs側のmy/wezterm-wheel-installが解釈する。
local function send_emacs_wheel(window, pane, direction, delta)
  local process = pane:get_foreground_process_name()
  local name = process and process:match("([^/\\]+)$")
  if not (name and name:lower():match("^emacs")) then
    return
  end

  local amount = tonumber(delta)
  if not amount then
    return
  end
  -- 実測: ゆっくり3〜4、普通9〜34、少し速め4〜60、最速76〜99。
  -- 単純な比例換算で最大12行。短時間で連続した回数は判定しない。
  local lines = math.max(1, math.min(12, math.ceil(math.abs(amount) / 8)))
  local sequence = string.format("\x1b[0;902;%d;%d~", direction, lines)
  window:perform_action(wezterm.action.SendString(sequence), pane)
end

config.mouse_bindings = {
  {
    event = { Down = { streak = 1, button = { WheelUp = 1 } } },
    mods = "NONE",
    mouse_reporting = true,
    action = wezterm.action_callback(function(window, pane)
      local event = window:current_event()
      local delta = event and event.Down and event.Down.button.WheelUp
      if delta then
        send_emacs_wheel(window, pane, 1, delta)
      end
    end),
  },
  {
    event = { Down = { streak = 1, button = { WheelDown = 1 } } },
    mods = "NONE",
    mouse_reporting = true,
    action = wezterm.action_callback(function(window, pane)
      local event = window:current_event()
      local delta = event and event.Down and event.Down.button.WheelDown
      if delta then
        send_emacs_wheel(window, pane, 2, delta)
      end
    end),
  },
}

-- キー設定。
--
-- LemではKitty Keyboard Protocolを使うため、通常の修飾キーはWezTerm側で
-- 個別に変換しない。以下はWezTerm自身のデフォルト操作と衝突するキー、
-- または実機確認でWezTermが修飾情報を失うことを確認したキーだけを扱う。
-- 2026-10-04にWezTerm + Lem(ncurses)で一つずつ外して確認済み。
config.keys = {
  -- Deleteはこの指定を外すとLemでBackspaceとして認識されるため明示的に送る。
  { key = "Delete", action = wezterm.action.SendKey { key = "Delete" } },

  -- WezTermのデフォルト割り当てを無効化してLemへ渡す。
  -- これらは指定を外すとLem側でキー入力を検出できなかった。
  {
    key = "Tab",
    mods = "CTRL",
    action = wezterm.action.DisableDefaultAssignment,
  },
  {
    key = "Tab",
    mods = "CTRL|SHIFT",
    action = wezterm.action.DisableDefaultAssignment,
  },
  {
    key = "PageUp",
    mods = "CTRL",
    action = wezterm.action.DisableDefaultAssignment,
  },
  {
    key = "PageDown",
    mods = "CTRL",
    action = wezterm.action.DisableDefaultAssignment,
  },
  {
    key = "PageUp",
    mods = "CTRL|SHIFT",
    action = wezterm.action.DisableDefaultAssignment,
  },
  {
    key = "phys:L",
    mods = "CMD|SHIFT",
    action = wezterm.action.SendString "\x1b[108;10u",
  },
  {
    key = "PageDown",
    mods = "CTRL|SHIFT",
    action = wezterm.action.DisableDefaultAssignment,
  },
  {
    key = "r",
    mods = "CMD",
    action = wezterm.action.DisableDefaultAssignment,
  },

  -- Cmd+FはWezTermの検索に割り当てられているため、無効化してLemへ渡す。
  {
    key = "f",
    mods = "CMD",
    action = wezterm.action.DisableDefaultAssignment,
  },

  -- Alt+EnterはWezTermの全画面切り替えに使わず、Emacsへ渡す。
  {
    key = "Enter",
    mods = "ALT",
    action = wezterm.action.DisableDefaultAssignment,
  },

  -- zshでは選択中は選択範囲、未選択時は直前のコマンドと実行結果をコピーする。
  -- EmacsなどのTUIには従来どおりCmd+CのKKPシーケンスを送る。
  {
    key = "c",
    mods = "CMD",
    action = wezterm.action_callback(function(window, pane)
      smart_copy.copy(wezterm, window, pane)
    end),
  },

  -- zsh/ZLE向けのCmdキー互換処理。
  -- zsh/ZLEはKKPを解釈しないため、KKPを有効化せずに使う。
  -- その状態ではCmd+左右は通常の左右キーと同じ入力になり、Cmd修飾を区別できない。
  -- そこでCmd+左右とCmd+Backspaceだけ、Cmd修飾を保持できるシーケンスへ変換する。
  -- zsh側の対応するbindkeyとセットで使用するため、片側だけ削除しないこと。
  -- Lemはこれらのシーケンスも正しく解釈できるため、Lem利用時にもそのまま使える。
  {
    key = "LeftArrow",
    mods = "CMD",
    action = wezterm.action.SendString "\x1b[1;9D",
  },
  {
    key = "RightArrow",
    mods = "CMD",
    action = wezterm.action.SendString "\x1b[1;9C",
  },
  {
    key = "Backspace",
    mods = "CMD",
    action = wezterm.action.SendString "\x1b[127;9u",
  },

  -- Cmd+Option+左右はLemへ渡さず、WezTermのタブ移動として使う。
  {
    key = "LeftArrow",
    mods = "CMD|ALT",
    action = wezterm.action.ActivateTabRelative(-1),
  },
  {
    key = "RightArrow",
    mods = "CMD|ALT",
    action = wezterm.action.ActivateTabRelative(1),
  },

  -- WezTerm互換処理。
  -- KKP flag 1を有効にした状態でも、Cmd+Shift+K/Z/F/Mは実機で
  -- それぞれ bare "k"/"z"/"f"/"m" として出力され、Cmd/Shiftが失われた。
  -- Cmd+Shift+Lも確実にEmacsへ送るため、同じ方式で明示的に割り当てる。
  -- これらのキーはKKP CSI-uシーケンスを直接送る。
  {
    key = "phys:K",
    mods = "CMD|SHIFT",
    action = wezterm.action.SendString "\x1b[107;10u",
  },
  {
    key = "phys:Z",
    mods = "CMD|SHIFT",
    action = wezterm.action.SendString "\x1b[122;10u",
  },
  {
    key = "phys:F",
    mods = "CMD|SHIFT",
    action = wezterm.action.SendString "\x1b[102;10u",
  },
  {
    key = "phys:M",
    mods = "CMD|SHIFT",
    action = wezterm.action.SendString "\x1b[109;10u",
  },
  {
    key = "phys:L",
    mods = "CMD|SHIFT",
    action = wezterm.action.SendString "\x1b[108;10u",
  },

  -- Cmd+TはLemへ渡さず、WezTermのタブ操作メニューとして使う。
  {
    key = "t",
    mods = "CMD",
    action = wezterm.action.ActivateKeyTable {
      name = "tab_actions",
      one_shot = false,
      until_unknown = true,
    },
  },

  -- Cmd+VでOSのクリップボードを前面の端末アプリへ貼り付ける。
  -- bracketed pasteに対応したEmacsなどでは、通常のペーストとして処理される。
  {
    key = "v",
    mods = "CMD",
    action = wezterm.action.PasteFrom "Clipboard",
  },

  -- Shift+PageUp/DownをEmacsへ渡す。
  {
    key = "PageUp",
    mods = "SHIFT",
    action = wezterm.action.DisableDefaultAssignment,
  },
  {
    key = "PageDown",
    mods = "SHIFT",
    action = wezterm.action.DisableDefaultAssignment,
  },
}

-- タブ操作。
config.key_tables = {
  tab_actions = {
    -- Shift+左右でタブの並び順を変更する。
    {
      key = "LeftArrow",
      mods = "SHIFT",
      action = wezterm.action.MoveTabRelative(-1),
    },
    {
      key = "RightArrow",
      mods = "SHIFT",
      action = wezterm.action.MoveTabRelative(1),
    },
    -- 現在のペインの縦横比に合わせて、長い辺を分ける方向へ分割する。
    {
      key = "s",
      action = wezterm.action_callback(function(window, pane)
        local pane_width
        local pane_height

        for _, pane_info in ipairs(window:active_tab():panes_with_info()) do
          if pane_info.is_active then
            pane_width = pane_info.pixel_width
            pane_height = pane_info.pixel_height
            break
          end
        end

        window:perform_action(wezterm.action.PopKeyTable, pane)

        if not pane_width or not pane_height then
          wezterm.log_error "Could not determine active pane dimensions"
          return
        end

        local direction = pane_height > pane_width and "Down" or "Right"
        window:perform_action(
          wezterm.action.SplitPane {
            direction = direction,
            size = { Percent = 50 },
          },
          pane
        )
      end),
    },
    -- 新しいタブを開いて終了する。
    {
      key = "t",
      action = wezterm.action.Multiple {
        wezterm.action.PopKeyTable,
        wezterm.action.SpawnTab "CurrentPaneDomain",
      },
    },
    -- 現在のタブの名前を変更して終了する。
    {
      key = "r",
      action = wezterm.action.Multiple {
        wezterm.action.PopKeyTable,
        wezterm.action.PromptInputLine {
          description = "新しいタブ名:",
          action = wezterm.action_callback(function(window, pane, line)
            if line and line ~= "" then
              window:active_tab():set_title(line)
            end
          end),
        },
      },
    },
    -- 操作をキャンセルする。
    {
      key = "Escape",
      action = wezterm.action.PopKeyTable,
    },
  },
}

-- ワークスペースの登録内容だけをPC固有の設定として読み込む。
-- 旧 local.lua は実行しない。起動・切り替え処理はGit管理側が担当する。
local workspace_file = wezterm.home_dir .. "/.config/wezterm-local/workspaces.lua"
wezterm.add_to_config_reload_watch_list(workspace_file)

local workspaces = {}
local file = io.open(workspace_file, "r")
if file then
  file:close()
  workspaces = dofile(workspace_file)
  assert(type(workspaces) == "table", "workspaces.lua must return a table")
end

-- 起動先の名前と作業フォルダもPC固有の定義から取得する。
-- 未指定の場合はWezTerm標準の default にする。
config.default_workspace = workspaces.default_workspace or "default"
for _, workspace in ipairs(workspaces) do
  if workspace.name == config.default_workspace then
    config.default_cwd = workspace.cwd
    break
  end
end

require("modules.workspace").setup(wezterm, config, workspaces)

-- 標準配色では背景画像と文字背景の透過も無効にする。
-- 背景処理は登録し、切り替え前のウィンドウの背景上書きも解除する。
if use_default_colors then
  config.text_background_opacity = 1.0
  require("modules.background").setup(wezterm, { background_enabled = false })
else
  config.text_background_opacity = 0.5
  require("modules.background").setup(wezterm, workspaces, colors.background)
end

-- コピーモードの移動キー。
local act = wezterm.action

config.key_tables = config.key_tables or {}
config.key_tables.copy_mode = config.key_tables.copy_mode or wezterm.gui.default_key_tables().copy_mode

local copy_mode_keys = {
  { key = "LeftArrow", mods = "SUPER", action = act.CopyMode "MoveToStartOfLine" },
  { key = "RightArrow", mods = "SUPER", action = act.CopyMode "MoveToEndOfLineContent" },
  { key = "UpArrow", mods = "SUPER", action = act.CopyMode "MoveToViewportTop" },
  { key = "DownArrow", mods = "SUPER", action = act.CopyMode "MoveToViewportBottom" },
}

for _, binding in ipairs(copy_mode_keys) do
  table.insert(config.key_tables.copy_mode, binding)
end

-- ターミナルの文字サイズは13.5を維持する。
config.font_size = 13.5

-- 行間
config.line_height = 1.1

-- フォント設定。
config.font = wezterm.font_with_fallback {
  "Menlo",
  "BIZ UDGothic",
}

-- カーソルスタイル
config.default_cursor_style = "BlinkingBar"
config.cursor_thickness = "2px"

-- 画面のチラつき（一瞬消えたりする）対策
-- 【候補1】描画を「Software」に変更（一番安定します）
-- config.front_end = "Software"

-- 【候補2】Softwareで直らない、または重い場合は「OpenGL」を試す
-- config.front_end = "OpenGL"

-- 【候補3】最新の描画エンジン「WebGpu」を試す
config.front_end = "WebGpu"

return config
