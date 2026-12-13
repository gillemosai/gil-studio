--[[
================================================================================
  Gil Studio para OBS  ·  v1.3.0
  Layouts animados de câmera, formas (círculo/quadrado/retângulo),
  zoom que segue o mouse e atalhos no teclado numérico.

  Autor: Gil Lemos (@gillemosai) · https://gillemosai.com
  Licença: MIT
  Funciona em: Windows 10/11 e Linux (sessão X11). macOS: experimental.
  Requer: OBS Studio 28 ou mais novo (recomendado 30+).
================================================================================
]]

local obs = obslua
local ffi = require("ffi")
local bit = require("bit")

local VERSION     = "1.3.0"
local FILTER_ID   = "gil_studio_shape"
local FILTER_NAME = "Gil Studio - Forma"

-- Nomes usados pelo botão "Montar cenário completo"
local SCN_MAIN   = "Gil Studio"
local SCN_CAM    = "Gil Studio - Câmera"
local SRC_BG     = "Gil Studio - Fundo"
local SRC_CAM_BG = "Gil Studio - Fundo da Câmera"
local SRC_WEBCAM = "Gil Studio - Webcam"
local SRC_SCREEN = "Gil Studio - Tela"
local BGR_FILTER_NAME = "Gil Studio - Remover Fundo"

local IS_WIN = ffi.os == "Windows"
local FUNDOS = {
  { "azul", "Tecnologia azul" }, { "laranja", "Tecnologia laranja" }, { "roxo", "Tecnologia roxo" },
  { "verde", "Tecnologia verde" }, { "grafite", "Tecnologia grafite" }, { "custom", "Minha imagem (campo abaixo)" },
}
local IS_MAC = ffi.os == "OSX"

-- ============================================================================
-- Configurações (preenchidas a partir da interface do script)
-- ============================================================================
local S = {}
local G = { settings = nil, props = nil, active = true }

-- Estado da animação
local st = {
  layout = "br", shape = "circle",
  anim_t = 1, from = nil, to = nil, cur = nil,
  zoom_on = false, zoom_level = 2.0, zoom_cur = 1.0,
  follow = true, cx = nil, cy = nil,
  last = {},
}

-- Instâncias do filtro de forma, indexadas pelo nome da fonte "pai"
local registry = {}

-- ============================================================================
-- Utilidades
-- ============================================================================
local function log(msg) obs.script_log(obs.LOG_INFO, "[Gil Studio] " .. msg) end
local function clamp(v, a, b) if v < a then return a elseif v > b then return b end return v end
local function lerp(a, b, t) return a + (b - a) * t end

local EASINGS = {
  cubic = function(t) if t < 0.5 then return 4 * t * t * t end return 1 - ((-2 * t + 2) ^ 3) / 2 end,
  quint = function(t) if t < 0.5 then return 16 * t ^ 5 end return 1 - ((-2 * t + 2) ^ 5) / 2 end,
  back  = function(t) local c1, c3 = 1.70158, 2.70158; return 1 + c3 * (t - 1) ^ 3 + c1 * (t - 1) ^ 2 end,
}

local function canvas()
  local ovi = obs.obs_video_info()
  if obs.obs_get_video_info(ovi) then return ovi.base_width, ovi.base_height end
  return 1920, 1080
end

local function approach(cur, target, speed, dt)
  return target + (cur - target) * math.exp(-speed * dt)
end

local function cdef(s) pcall(ffi.cdef, s) end

-- ============================================================================
-- Posição do mouse (Windows / Linux X11 / macOS experimental)
-- ============================================================================
local mouse = { get = nil, close = nil }

local function init_mouse()
  if IS_WIN then
    cdef("typedef struct { long x; long y; } SF_POINT;")
    cdef("int GetCursorPos(SF_POINT* p);")
    local ok, u32 = pcall(ffi.load, "user32")
    if ok then
      local p = ffi.new("SF_POINT")
      mouse.get = function()
        if u32.GetCursorPos(p) ~= 0 then return tonumber(p.x), tonumber(p.y) end
      end
    end
  elseif IS_MAC then
    cdef("typedef struct { double x; double y; } SF_CGPoint;")
    cdef("void* CGEventCreate(void* src);")
    cdef("SF_CGPoint CGEventGetLocation(void* ev);")
    cdef("void CFRelease(void* cf);")
    local ok, cg = pcall(ffi.load, "/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices")
    if ok then
      mouse.get = function()
        local e = cg.CGEventCreate(nil)
        if e == nil then return nil end
        local p = cg.CGEventGetLocation(e)
        cg.CFRelease(e)
        return p.x, p.y
      end
    end
  else
    cdef("typedef struct _XDisplay SF_Display;")
    cdef("typedef unsigned long SF_Window;")
    cdef("SF_Display* XOpenDisplay(const char* name);")
    cdef("SF_Window XDefaultRootWindow(SF_Display* d);")
    cdef("int XQueryPointer(SF_Display*, SF_Window, SF_Window*, SF_Window*, int*, int*, int*, int*, unsigned int*);")
    cdef("int XCloseDisplay(SF_Display* d);")
    local ok, x11 = pcall(ffi.load, "X11")
    if not ok then ok, x11 = pcall(ffi.load, "libX11.so.6") end
    if ok then
      local dpy = x11.XOpenDisplay(nil)
      if dpy ~= nil then
        local root = x11.XDefaultRootWindow(dpy)
        local rr, cr = ffi.new("SF_Window[1]"), ffi.new("SF_Window[1]")
        local rx, ry, wx, wy = ffi.new("int[1]"), ffi.new("int[1]"), ffi.new("int[1]"), ffi.new("int[1]")
        local mask = ffi.new("unsigned int[1]")
        mouse.get = function()
          if x11.XQueryPointer(dpy, root, rr, cr, rx, ry, wx, wy, mask) ~= 0 then
            return rx[0], ry[0]
          end
        end
        mouse.close = function() x11.XCloseDisplay(dpy) end
      end
    end
  end
  if mouse.get then log("Leitura do mouse ativa (" .. ffi.os .. ")")
  else log("AVISO: não foi possível ler a posição do mouse. O zoom vai usar o centro da tela.") end
end

-- ============================================================================
-- Filtro "Gil Studio - Forma": recorta, arredonda, faz círculo e borda
-- ============================================================================
local SHADER = [[
uniform float4x4 ViewProj;
uniform texture2d image;

uniform float uv_x;
uniform float uv_y;
uniform float uv_w;
uniform float uv_h;
uniform float out_w;
uniform float out_h;
uniform float radius;
uniform float border;
uniform float border_r;
uniform float border_g;
uniform float border_b;
uniform float border_a;

sampler_state textureSampler {
  Filter   = Linear;
  AddressU = Clamp;
  AddressV = Clamp;
};

struct VertData {
  float4 pos : POSITION;
  float2 uv  : TEXCOORD0;
};

VertData VSDefault(VertData v_in)
{
  VertData v_out;
  v_out.pos = mul(float4(v_in.pos.xyz, 1.0), ViewProj);
  v_out.uv  = v_in.uv;
  return v_out;
}

float4 PSShape(VertData v_in) : TARGET
{
  float2 src_uv = float2(uv_x, uv_y) + v_in.uv * float2(uv_w, uv_h);
  float4 c = image.Sample(textureSampler, src_uv);

  float2 size  = float2(max(out_w, 1.0), max(out_h, 1.0));
  float2 hs    = size * 0.5;
  float2 p     = (v_in.uv - 0.5) * size;
  float  r     = min(radius, min(hs.x, hs.y));
  float2 q     = abs(p) - (hs - r);
  float  d     = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;

  float alpha  = clamp(0.5 - d, 0.0, 1.0);
  float inner  = clamp(0.5 - (d + border), 0.0, 1.0);
  float bmix   = lerp(1.0, inner, step(0.01, border));

  float4 bc  = float4(border_r, border_g, border_b, border_a);
  float4 col = lerp(bc, c, bmix);
  col.a = col.a * alpha;
  return col;
}

technique Draw
{
  pass
  {
    vertex_shader = VSDefault(v_in);
    pixel_shader  = PSShape(v_in);
  }
}
]]

local PARAMS = { "uv_x", "uv_y", "uv_w", "uv_h", "out_w", "out_h", "radius", "border",
                 "border_r", "border_g", "border_b", "border_a" }

local shape_info = {}
shape_info.id = FILTER_ID
shape_info.type = obs.OBS_SOURCE_TYPE_FILTER
shape_info.output_flags = obs.OBS_SOURCE_VIDEO

shape_info.get_name = function() return FILTER_NAME end

shape_info.create = function(settings, source)
  local data = {
    source = source, width = 0, height = 0, controlled = false,
    v = { uv_x = 0, uv_y = 0, uv_w = 1, uv_h = 1, out_w = 1, out_h = 1, radius = 0, border = 0,
          border_r = 1, border_g = 1, border_b = 1, border_a = 1 },
    params = {},
  }
  obs.obs_enter_graphics()
  data.effect = obs.gs_effect_create(SHADER, nil, nil)
  if data.effect ~= nil then
    for _, n in ipairs(PARAMS) do data.params[n] = obs.gs_effect_get_param_by_name(data.effect, n) end
  end
  obs.obs_leave_graphics()
  if data.effect == nil then
    log("ERRO: não foi possível compilar o shader do filtro de forma.")
    return nil
  end
  return data
end

shape_info.destroy = function(data)
  if data == nil then return end
  for k, v in pairs(registry) do if v == data then registry[k] = nil end end
  if data.effect ~= nil then
    obs.obs_enter_graphics()
    obs.gs_effect_destroy(data.effect)
    obs.obs_leave_graphics()
    data.effect = nil
  end
end

shape_info.video_tick = function(data, seconds)
  local target = obs.obs_filter_get_target(data.source)
  if target ~= nil then
    data.width  = obs.obs_source_get_base_width(target)
    data.height = obs.obs_source_get_base_height(target)
  else
    data.width, data.height = 0, 0
  end
  local parent = obs.obs_filter_get_parent(data.source)
  if parent ~= nil then
    local name = obs.obs_source_get_name(parent)
    if name then registry[name] = data end
  end
end

shape_info.video_render = function(data, effect)
  if data.effect == nil or data.width == 0 or data.height == 0 then
    obs.obs_source_skip_video_filter(data.source)
    return
  end
  if not data.controlled then
    local v = data.v
    v.uv_x, v.uv_y, v.uv_w, v.uv_h = 0, 0, 1, 1
    v.out_w, v.out_h, v.radius, v.border = data.width, data.height, 0, 0
  end
  if not obs.obs_source_process_filter_begin(data.source, obs.GS_RGBA, obs.OBS_NO_DIRECT_RENDERING) then
    return
  end
  for n, p in pairs(data.params) do obs.gs_effect_set_float(p, data.v[n]) end
  obs.obs_source_process_filter_end(data.source, data.effect, data.width, data.height)
end

shape_info.get_width  = function(data) return data.width end
shape_info.get_height = function(data) return data.height end

-- ============================================================================
-- Layouts
-- ============================================================================
local LAYOUT_NAMES = {
  tl = "Câmera no canto superior esquerdo", tr = "Câmera no canto superior direito",
  bl = "Câmera no canto inferior esquerdo", br = "Câmera no canto inferior direito",
  bc = "Câmera embaixo, no centro", full = "Câmera em tela cheia",
  split_left = "Lado a lado (câmera à esquerda)", split_right = "Lado a lado (câmera à direita)",
  screen_only = "Só a tela (esconde a câmera)",
}
local SHAPES = { "circle", "square", "rect" }
local SHAPE_LABEL = { circle = "Círculo", square = "Quadrado", rect = "Retângulo" }

local function border_rgba()
  local c = S.border_color or 0xFFFF8A1E
  return bit.band(c, 0xFF) / 255, bit.band(bit.rshift(c, 8), 0xFF) / 255,
         bit.band(bit.rshift(c, 16), 0xFF) / 255, bit.band(bit.rshift(c, 24), 0xFF) / 255
end

local function compute_target(layout, shape)
  local W, H = canvas()
  local m = S.margin or 40
  local gap = m
  local scr = { x = 0, y = 0, w = W, h = H, r = 0 }
  local cam

  local ph = H * (S.pip or 0.3)
  local aspect = 1
  if shape == "rect" then aspect = 16 / 9; ph = ph * 0.85 end
  local pw = ph * aspect
  local pr = (shape == "circle") and (math.min(pw, ph) / 2) or (S.radius or 28)
  local pb = S.border or 0

  if layout == "tl" then cam = { x = m, y = m }
  elseif layout == "tr" then cam = { x = W - pw - m, y = m }
  elseif layout == "bl" then cam = { x = m, y = H - ph - m }
  elseif layout == "br" then cam = { x = W - pw - m, y = H - ph - m }
  elseif layout == "bc" then cam = { x = (W - pw) / 2, y = H - ph - m }
  elseif layout == "screen_only" then cam = { x = W + m * 2, y = H - ph - m }
  end

  if cam then
    cam.w, cam.h, cam.r, cam.b = pw, ph, pr, pb
  elseif layout == "full" then
    cam = { x = 0, y = 0, w = W, h = H, r = 0, b = 0 }
  else
    local ratio = S.split_ratio or 0.66
    local L = W * ratio
    local R = W - L
    local rr = S.radius or 28
    if layout == "split_right" then
      scr = { x = m, y = m, w = L - m - gap / 2, h = H - 2 * m, r = rr }
      cam = { x = L + gap / 2, y = m, w = W - m - (L + gap / 2), h = H - 2 * m, r = rr, b = 0 }
    else -- split_left
      cam = { x = m, y = m, w = R - m - gap / 2, h = H - 2 * m, r = rr, b = 0 }
      scr = { x = R + gap / 2, y = m, w = W - m - (R + gap / 2), h = H - 2 * m, r = rr }
    end
  end
  return { cam = cam, scr = scr }
end

local function copy_layout(l)
  local o = { cam = {}, scr = {} }
  for k, v in pairs(l.cam) do o.cam[k] = v end
  for k, v in pairs(l.scr) do o.scr[k] = v end
  return o
end

local function lerp_layout(a, b, t)
  local o = { cam = {}, scr = {} }
  for k, v in pairs(b.cam) do o.cam[k] = lerp(a.cam[k] or v, v, t) end
  for k, v in pairs(b.scr) do o.scr[k] = lerp(a.scr[k] or v, v, t) end
  return o
end

local function go_to_layout(layout, instant)
  st.layout = layout
  local target = compute_target(layout, st.shape)
  if instant or st.cur == nil then
    st.cur, st.from, st.to, st.anim_t = target, target, target, 1
  else
    st.from = copy_layout(st.cur)
    st.to = target
    st.anim_t = 0
  end
  st.last = {}
end

local function set_shape(shape)
  st.shape = shape
  go_to_layout(st.layout)
end

local function cycle_shape()
  for i, s in ipairs(SHAPES) do
    if s == st.shape then set_shape(SHAPES[(i % #SHAPES) + 1]); return end
  end
  set_shape("circle")
end

-- ============================================================================
-- Aplicação nos itens da cena
-- ============================================================================
local function find_item(scene, name)
  if name == nil or name == "" then return nil end
  local item = nil
  if obs.obs_scene_find_source_recursive then item = obs.obs_scene_find_source_recursive(scene, name) end
  if item == nil then item = obs.obs_scene_find_source(scene, name) end
  return item
end

local function changed(key, vals)
  local prev = st.last[key]
  local diff = prev == nil
  if not diff then
    for i = 1, #vals do if math.abs(vals[i] - prev[i]) > 0.01 then diff = true; break end end
  end
  if diff then st.last[key] = vals end
  return diff
end

local function place_item(key, item, x, y, sx, sy)
  if not changed(key, { x, y, sx, sy }) then return end
  obs.obs_sceneitem_defer_update_begin(item)
  obs.obs_sceneitem_set_alignment(item, 5) -- topo + esquerda
  obs.obs_sceneitem_set_bounds_type(item, obs.OBS_BOUNDS_NONE)
  obs.obs_sceneitem_set_rot(item, 0)
  local crop = obs.obs_sceneitem_crop()
  obs.obs_sceneitem_set_crop(item, crop)
  local pos = obs.vec2(); pos.x = x; pos.y = y
  obs.obs_sceneitem_set_pos(item, pos)
  local sc = obs.vec2(); sc.x = sx; sc.y = sy
  obs.obs_sceneitem_set_scale(item, sc)
  obs.obs_sceneitem_defer_update_end(item)
end

local function mouse_in_source(sw, sh)
  if not mouse.get then return sw / 2, sh / 2 end
  local gx, gy = mouse.get()
  if gx == nil then return nil end
  local mw = (S.mon_w and S.mon_w > 0) and S.mon_w or sw
  local mh = (S.mon_h and S.mon_h > 0) and S.mon_h or sh
  local x = (gx - (S.mon_x or 0)) * (sw / mw)
  local y = (gy - (S.mon_y or 0)) * (sh / mh)
  return clamp(x, 0, sw), clamp(y, 0, sh)
end

local function apply(dt)
  if st.cur == nil then return end
  local scene_src = obs.obs_get_source_by_name(S.scene or "")
  if scene_src == nil then return end
  local scene = obs.obs_scene_from_source(scene_src)
  if scene == nil then obs.obs_source_release(scene_src); return end

  local br, bg, bb, ba = border_rgba()

  -- ---------------- TELA (monitor) com zoom ----------------
  local scr_src = obs.obs_get_source_by_name(S.screen or "")
  if scr_src ~= nil then
    local item = find_item(scene, S.screen)
    local sw, sh = obs.obs_source_get_base_width(scr_src), obs.obs_source_get_base_height(scr_src)
    if item ~= nil and sw > 0 and sh > 0 then
      local box = st.cur.scr
      local s = math.min(box.w / sw, box.h / sh)
      local w, h = sw * s, sh * s
      local x, y = box.x + (box.w - w) / 2, box.y + (box.h - h) / 2

      -- zoom
      local zt = st.zoom_on and st.zoom_level or 1.0
      st.zoom_cur = approach(st.zoom_cur, zt, S.zoom_speed or 5, dt)
      if math.abs(st.zoom_cur - zt) < 0.0005 then st.zoom_cur = zt end
      local z = math.max(1.0, st.zoom_cur)
      local cw, ch = sw / z, sh / z

      if st.cx == nil then st.cx, st.cy = sw / 2, sh / 2 end
      if st.follow and st.zoom_on then
        local mx, my = mouse_in_source(sw, sh)
        if mx then
          local tz = math.max(1.0, zt)
          local tcw, tch = sw / tz, sh / tz
          mx = clamp(mx, tcw / 2, sw - tcw / 2)
          my = clamp(my, tch / 2, sh - tch / 2)
          st.cx = approach(st.cx, mx, S.follow_speed or 6, dt)
          st.cy = approach(st.cy, my, S.follow_speed or 6, dt)
        end
      end
      local cx = clamp(st.cx, cw / 2, sw - cw / 2)
      local cy = clamp(st.cy, ch / 2, sh - ch / 2)

      local data = registry[S.screen]
      if data then
        local v = data.v
        data.controlled = true
        v.uv_x, v.uv_y = (cx - cw / 2) / sw, (cy - ch / 2) / sh
        v.uv_w, v.uv_h = 1 / z, 1 / z
        v.out_w, v.out_h = w, h
        v.radius, v.border = box.r or 0, 0
      end
      place_item("scr", item, x, y, w / sw, h / sh)
    end
    obs.obs_source_release(scr_src)
  end

  -- ---------------- CÂMERA ----------------
  local cam_src = obs.obs_get_source_by_name(S.camera or "")
  if cam_src ~= nil then
    local item = find_item(scene, S.camera)
    local sw, sh = obs.obs_source_get_base_width(cam_src), obs.obs_source_get_base_height(cam_src)
    if item ~= nil and sw > 0 and sh > 0 then
      local box = st.cur.cam
      local bw, bh = math.max(box.w, 1), math.max(box.h, 1)
      local ab, as = bw / bh, sw / sh
      local uw, uh = 1, 1
      if as > ab then uw = ab / as else uh = as / ab end
      local czoom = math.max(1.0, S.cam_zoom or 1.0)
      uw, uh = uw / czoom, uh / czoom
      local ux = (1 - uw) / 2 + (S.cam_offset_x or 0) * (1 - uw) / 2
      local uy = (1 - uh) / 2 + (S.cam_offset_y or 0) * (1 - uh) / 2

      local data = registry[S.camera]
      if data then
        local v = data.v
        data.controlled = true
        v.uv_x, v.uv_y, v.uv_w, v.uv_h = ux, uy, uw, uh
        v.out_w, v.out_h = bw, bh
        v.radius, v.border = box.r or 0, box.b or 0
        v.border_r, v.border_g, v.border_b, v.border_a = br, bg, bb, ba
      end
      place_item("cam", item, box.x, box.y, bw / sw, bh / sh)
    end
    obs.obs_source_release(cam_src)
  end

  obs.obs_source_release(scene_src)
end

-- ============================================================================
-- Filtros: garantir / remover
-- ============================================================================
local function ensure_shape_filter(name)
  if name == nil or name == "" then return end
  local src = obs.obs_get_source_by_name(name)
  if src == nil then return end
  local f = obs.obs_source_get_filter_by_name(src, FILTER_NAME)
  if f == nil then
    f = obs.obs_source_create_private(FILTER_ID, FILTER_NAME, nil)
    if f ~= nil then obs.obs_source_filter_add(src, f); log("Filtro de forma adicionado em: " .. name) end
  end
  if f ~= nil then obs.obs_source_release(f) end
  obs.obs_source_release(src)
end

local function each_source(fn)
  local list = obs.obs_enum_sources()
  if list then for _, s in ipairs(list) do fn(s) end obs.source_list_release(list) end
  local scenes = obs.obs_frontend_get_scenes()
  if scenes then for _, s in ipairs(scenes) do fn(s) end obs.source_list_release(scenes) end
end

local function remove_shape_filters()
  each_source(function(s)
    local f = obs.obs_source_get_filter_by_name(s, FILTER_NAME)
    if f ~= nil then obs.obs_source_filter_remove(s, f); obs.obs_source_release(f) end
  end)
  registry = {}
  log("Filtros do Gil Studio removidos.")
end

local function filter_type_exists(id)
  local name = obs.obs_source_get_display_name(id)
  return name ~= nil and name ~= ""
end

local function add_filter(src, id, name, fill)
  local f = obs.obs_source_get_filter_by_name(src, name)
  if f ~= nil then obs.obs_source_release(f); return true end
  if not filter_type_exists(id) then return false end
  local d = obs.obs_data_create()
  if fill then fill(d) end
  f = obs.obs_source_create_private(id, name, d)
  obs.obs_data_release(d)
  if f == nil then return false end
  obs.obs_source_filter_add(src, f)
  obs.obs_source_release(f)
  return true
end

-- ============================================================================
-- Cenário completo automático
-- ============================================================================
local function asset(file) return script_path() .. "assets/" .. file end

local function get_or_create_source(name, id, fill)
  local src = obs.obs_get_source_by_name(name)
  if src ~= nil then return src end
  local d = obs.obs_data_create()
  if fill then fill(d) end
  src = obs.obs_source_create(id, name, d, nil)
  obs.obs_data_release(d)
  return src
end

local function find_source_by_ids(ids)
  local found = nil
  local list = obs.obs_enum_sources()
  if list then
    for _, s in ipairs(list) do
      local id = obs.obs_source_get_unversioned_id(s)
      for _, want in ipairs(ids) do
        if id == want and found == nil then found = obs.obs_source_get_name(s) end
      end
    end
    obs.source_list_release(list)
  end
  return found
end

local function get_or_create_scene(name)
  local src = obs.obs_get_source_by_name(name)
  if src ~= nil then return src end
  local scene = obs.obs_scene_create(name)
  src = obs.obs_get_source_by_name(name)
  obs.obs_scene_release(scene)
  return src
end

local function add_to_scene(scene_src, src)
  local scene = obs.obs_scene_from_source(scene_src)
  local name = obs.obs_source_get_name(src)
  local item = obs.obs_scene_find_source(scene, name)
  if item == nil then item = obs.obs_scene_add(scene, src) end
  return item
end

local function cover_canvas(item)
  local W, H = canvas()
  obs.obs_sceneitem_set_alignment(item, 5)
  local pos = obs.vec2(); pos.x = 0; pos.y = 0
  obs.obs_sceneitem_set_pos(item, pos)
  local b = obs.vec2(); b.x = W; b.y = H
  obs.obs_sceneitem_set_bounds(item, b)
  obs.obs_sceneitem_set_bounds_type(item, obs.OBS_BOUNDS_SCALE_OUTER)
  obs.obs_sceneitem_set_bounds_alignment(item, 0)
end

local function resolve_bg(choice, custom)
  if choice == "custom" then
    if custom and custom ~= "" then return custom end
    choice = "azul"
  end
  if choice == nil or choice == "" then choice = "azul" end
  return asset("fundo-tech-" .. choice .. ".png")
end

local function set_image_file(name, file)
  local src = obs.obs_get_source_by_name(name)
  if src == nil then return end
  local d = obs.obs_data_create()
  obs.obs_data_set_string(d, "file", file)
  obs.obs_source_update(src, d)
  obs.obs_data_release(d)
  obs.obs_source_release(src)
end

-- arquivo que o Gil Studio Matting observa para trocar o fundo atrás da pessoa
local function shared_bg_path()
  local home = os.getenv("HOME") or os.getenv("USERPROFILE") or ""
  return home .. "/.gil-studio-fundo-camera.txt"
end

local function apply_backgrounds()
  local scene_bg = resolve_bg(S.bg_choice, S.bg_image)
  local cam_bg = resolve_bg(S.cam_bg_choice, S.cam_bg_image)
  set_image_file(SRC_BG, scene_bg)
  set_image_file(SRC_CAM_BG, cam_bg)
  local f = io.open(shared_bg_path(), "w")
  if f then
    f:write(cam_bg .. "\n" .. tostring(S.cam_bg_blur or 0) .. "\n" .. tostring(S.cam_bg_dark or 0) .. "\n")
    f:close()
  end
end

-- ============================================================================
-- Selo animado da tela cheia: pílula com o @ + etiqueta "Segue aí!"
-- ============================================================================
local SCN_SELO     = "Gil Studio - Selo"
local SCN_TAG      = "Gil Studio - Selo Etiqueta"
local SRC_PILL     = "Gil Studio - Selo Pílula"
local SRC_HANDLE   = "Gil Studio - Selo @"
local SRC_TAG_BG   = "Gil Studio - Selo Etiqueta Fundo"
local SRC_TAG_TXT  = "Gil Studio - Selo Etiqueta Texto"
local SRC_ARROW    = "Gil Studio - Selo Mão"
local SELO_OPACITY = "Gil Studio - Selo Opacidade"

-- cores da marca em ABGR (formato do OBS)
local C_NAVY   = 0xE0331A11 -- #111a33 com ~88% de opacidade
local C_ORANGE = 0xFF1A7AFF -- #ff7a1a
local C_WHITE  = 0xFFFFFFFF

local sl = { t = 0, playing = false, test = false, exit_t = nil, last = {}, sig = {}, geo = nil, font = nil }

local function sl_changed(key, vals)
  local prev = sl.last[key]
  local diff = prev == nil
  if not diff then
    for i = 1, #vals do if math.abs(vals[i] - prev[i]) > 0.01 then diff = true; break end end
  end
  if diff then sl.last[key] = vals end
  return diff
end

local function selo_font()
  if sl.font then return sl.font[1], sl.font[2] end
  local face, style = "Inter", "ExtraBold"
  if IS_WIN then face, style = "Segoe UI", "Bold"
  elseif IS_MAC then face, style = "Helvetica Neue", "Bold"
  else
    local ok = false
    local p = io.popen('fc-list "Inter:style=ExtraBold" 2>/dev/null')
    if p then
      local out = p:read("*a") or ""
      p:close()
      ok = out:find("Inter", 1, true) ~= nil
    end
    if not ok then face, style = "Sans", "Bold" end
  end
  sl.font = { face, style }
  return face, style
end

local function selo_text_id() return IS_WIN and "text_gdiplus_v2" or "text_ft2_source_v2" end

local function selo_color_id()
  for _, id in ipairs({ "color_source_v3", "color_source_v2", "color_source" }) do
    if filter_type_exists(id) then return id end
  end
  return "color_source_v3"
end

local function selo_text_fill(d, text, size, color)
  color = color or C_WHITE
  local face, style = selo_font()
  local f = obs.obs_data_create()
  obs.obs_data_set_string(f, "face", face)
  obs.obs_data_set_string(f, "style", style)
  obs.obs_data_set_int(f, "size", size)
  obs.obs_data_set_int(f, "flags", style == "Bold" and 1 or 0)
  obs.obs_data_set_obj(d, "font", f)
  obs.obs_data_release(f)
  obs.obs_data_set_string(d, "text", text)
  obs.obs_data_set_int(d, "color", color)
  obs.obs_data_set_int(d, "color1", color)
  obs.obs_data_set_int(d, "color2", color)
end

local function selo_update_text(name, text, size, color)
  local key = "txt:" .. name
  local sig = text .. "|" .. size
  if sl.sig[key] == sig then return end
  local src = obs.obs_get_source_by_name(name)
  if src == nil then return end
  sl.sig[key] = sig
  local d = obs.obs_data_create()
  selo_text_fill(d, text, size, color)
  obs.obs_source_update(src, d)
  obs.obs_data_release(d)
  obs.obs_source_release(src)
end

local function selo_update_color(name, w, h, color)
  local key = "col:" .. name
  local sig = string.format("%d|%d|%d", w, h, color)
  if sl.sig[key] == sig then return end
  local src = obs.obs_get_source_by_name(name)
  if src == nil then return end
  sl.sig[key] = sig
  local d = obs.obs_data_create()
  obs.obs_data_set_int(d, "color", color)
  obs.obs_data_set_int(d, "width", w)
  obs.obs_data_set_int(d, "height", h)
  obs.obs_source_update(src, d)
  obs.obs_data_release(d)
  obs.obs_source_release(src)
end

local function selo_src_size(name)
  local src = obs.obs_get_source_by_name(name)
  if src == nil then return 0, 0 end
  local w, h = obs.obs_source_get_width(src), obs.obs_source_get_height(src)
  obs.obs_source_release(src)
  return w, h
end

local function with_scene_item(scene_name, src_name, fn)
  local ss = obs.obs_get_source_by_name(scene_name)
  if ss == nil then return end
  local sc = obs.obs_scene_from_source(ss)
  if sc ~= nil then
    local it = obs.obs_scene_find_source(sc, src_name)
    if it ~= nil then fn(it) end
  end
  obs.obs_source_release(ss)
end

local function item_xform(it, x, y, sx, sy, rot, align, crop_r)
  obs.obs_sceneitem_defer_update_begin(it)
  obs.obs_sceneitem_set_alignment(it, align)
  obs.obs_sceneitem_set_bounds_type(it, obs.OBS_BOUNDS_NONE)
  obs.obs_sceneitem_set_rot(it, rot)
  local crop = obs.obs_sceneitem_crop()
  crop.right = crop_r or 0
  obs.obs_sceneitem_set_crop(it, crop)
  local pos = obs.vec2(); pos.x = x; pos.y = y
  obs.obs_sceneitem_set_pos(it, pos)
  local sc = obs.vec2(); sc.x = sx; sc.y = sy
  obs.obs_sceneitem_set_scale(it, sc)
  obs.obs_sceneitem_defer_update_end(it)
end

-- tamanhos e posições (tudo proporcional ao canvas; 1080p = 1.0)
local function selo_layout()
  local W, H = canvas()
  local k = H / 1080
  local handle = S.selo_handle
  if handle == nil or handle == "" then handle = "@gillemosai" end
  local tag = S.selo_tag or ""
  local hs, ts = math.floor(56 * k + 0.5), math.floor(38 * k + 0.5)
  selo_update_text(SRC_HANDLE, handle, hs)
  selo_update_text(SRC_TAG_TXT, tag, ts)

  local tw, th = selo_src_size(SRC_HANDLE)
  if tw <= 0 or th <= 0 then tw, th = #handle * hs * 0.62, hs * 1.25 end
  local aw0, ah0 = selo_src_size(SRC_ARROW)
  if aw0 <= 0 or ah0 <= 0 then aw0, ah0 = 116, 95 end
  local asc = 60 * k / ah0 -- a mãozinha 👉 (PNG) com ~60 px de altura em 1080p
  local aw, ah = aw0 * asc, ah0 * asc
  local ttw, tth = selo_src_size(SRC_TAG_TXT)
  if ttw <= 0 or tth <= 0 then ttw, tth = #tag * ts * 0.6, ts * 1.25 end

  local ph = math.floor(th + 22 * k + 0.5)
  local pw = math.floor(tw + ph * 0.9 + 0.5)
  local tagw = math.floor(ttw + 40 * k + 0.5)
  local tagh = math.floor(tth + 14 * k + 0.5)
  local tagon = tag ~= ""
  local m = (S.margin and S.margin > 0) and S.margin or 48

  -- bloco [mãozinha] [pílula] [etiqueta], centralizado pela largura total
  local gap = 20 * k
  local total = pw
  if tagon then total = tagw + gap + aw + gap + pw end
  local left = -total / 2
  local tagx, arrx, pillx = 0, 0, 0
  if tagon then
    arrx = left + aw / 2
    pillx = left + aw + gap + pw / 2
    tagx = left + aw + gap + pw + gap + tagw / 2
  end
  local g = { W = W, H = H, k = k, tw = tw, th = th, pw = pw, ph = ph, tagw = tagw, tagh = tagh, tagon = tagon,
              aw = aw, ah = ah, asc = asc, tagx = tagx, arrx = arrx, pillx = pillx,
              cx = W / 2, cy = H - m * k - ph / 2 }
  local sig = string.format("%d|%d|%d|%d|%d|%d|%d|%d|%d|%d", W, H, pw, ph, tagw, tagh, tw, th, aw, tagon and 1 or 0)
  local first = sl.geo == nil
  sl.geo = g
  if sig == sl.sig.geo and not first then return end
  sl.sig.geo = sig

  selo_update_color(SRC_PILL, pw, ph, C_NAVY)
  selo_update_color(SRC_TAG_BG, tagw, tagh, C_ORANGE)
  -- dentro da cena do selo o centro da pílula é o centro do canvas
  with_scene_item(SCN_SELO, SRC_PILL, function(it) item_xform(it, W / 2 + pillx, H / 2, 1, 1, 0, 0) end)
  with_scene_item(SCN_TAG, SRC_TAG_BG, function(it) item_xform(it, W / 2, H / 2, 1, 1, 0, 0) end)
  with_scene_item(SCN_TAG, SRC_TAG_TXT, function(it) item_xform(it, W / 2, H / 2, 1, 1, 0, 0) end)
  sl.last = {}
end

-- parâmetros do filtro de forma (arredondar + borda) da pílula e da etiqueta
local function selo_shape_params()
  local g = sl.geo
  if g == nil then return end
  local d = registry[SRC_PILL]
  if d then
    local v = d.v
    d.controlled = true
    v.uv_x, v.uv_y, v.uv_w, v.uv_h = 0, 0, 1, 1
    v.out_w, v.out_h, v.radius, v.border = g.pw, g.ph, g.ph / 2, math.max(2, 3 * g.k)
    v.border_r, v.border_g, v.border_b, v.border_a = 1.0, 0.478, 0.102, 1
  end
  d = registry[SRC_TAG_BG]
  if d then
    local v = d.v
    d.controlled = true
    v.uv_x, v.uv_y, v.uv_w, v.uv_h = 0, 0, 1, 1
    v.out_w, v.out_h, v.radius, v.border = g.tagw, g.tagh, g.tagh * 0.32, math.max(2, 3 * g.k)
    v.border_r, v.border_g, v.border_b, v.border_a = 1, 1, 1, 1
  end
end

local function selo_set_opacity(op)
  local src = obs.obs_get_source_by_name(SCN_SELO)
  if src == nil then return end
  local f = obs.obs_source_get_filter_by_name(src, SELO_OPACITY)
  if f ~= nil then
    local d = obs.obs_data_create()
    obs.obs_data_set_double(d, "opacity", op)
    obs.obs_source_update(f, d)
    obs.obs_data_release(d)
    obs.obs_source_release(f)
  end
  obs.obs_source_release(src)
end

local function selo_set_visible(on)
  if not S.scene or S.scene == "" then return end
  with_scene_item(S.scene, SCN_SELO, function(it) obs.obs_sceneitem_set_visible(it, on) end)
end

-- cria tudo que o selo precisa (pode chamar quantas vezes quiser)
local function selo_ensure()
  if not S.scene or S.scene == "" then return false end
  local main = obs.obs_get_source_by_name(S.scene)
  if main == nil then return false end
  if obs.obs_scene_from_source(main) == nil then obs.obs_source_release(main); return false end

  local txt_id = selo_text_id()
  local pill = get_or_create_source(SRC_PILL, selo_color_id(), function(d)
    obs.obs_data_set_int(d, "color", C_NAVY); obs.obs_data_set_int(d, "width", 600); obs.obs_data_set_int(d, "height", 100)
  end)
  local handle = get_or_create_source(SRC_HANDLE, txt_id, function(d) selo_text_fill(d, "@gillemosai", 56) end)
  local tagbg = get_or_create_source(SRC_TAG_BG, selo_color_id(), function(d)
    obs.obs_data_set_int(d, "color", C_ORANGE); obs.obs_data_set_int(d, "width", 200); obs.obs_data_set_int(d, "height", 60)
  end)
  local legacy = obs.obs_get_source_by_name("Gil Studio - Selo Seta") -- versão antiga (seta de texto)
  if legacy ~= nil then obs.obs_source_remove(legacy); obs.obs_source_release(legacy) end
  local arrow = get_or_create_source(SRC_ARROW, "image_source", function(d) obs.obs_data_set_string(d, "file", asset("selo-mao.png")) end)
  local tagtxt = get_or_create_source(SRC_TAG_TXT, txt_id, function(d) selo_text_fill(d, "Segue aí!", 38) end)
  local tag_scene = get_or_create_scene(SCN_TAG)
  local selo_scene = get_or_create_scene(SCN_SELO)

  if pill and handle and arrow and tagbg and tagtxt and tag_scene and selo_scene then
    add_to_scene(tag_scene, tagbg)
    add_to_scene(tag_scene, tagtxt)
    add_to_scene(selo_scene, pill)
    add_to_scene(selo_scene, handle)
    add_to_scene(selo_scene, arrow)
    add_to_scene(selo_scene, tag_scene)
    add_filter(selo_scene, "color_filter_v2", SELO_OPACITY, function(d) obs.obs_data_set_double(d, "opacity", 1.0) end)
    ensure_shape_filter(SRC_PILL)
    ensure_shape_filter(SRC_TAG_BG)

    local mscene = obs.obs_scene_from_source(main)
    if obs.obs_scene_find_source(mscene, SCN_SELO) == nil then
      local mi = obs.obs_scene_add(mscene, selo_scene)
      if mi ~= nil then
        obs.obs_sceneitem_set_visible(mi, false)
        obs.obs_sceneitem_set_order(mi, obs.OBS_ORDER_MOVE_TOP)
        log("Selo da tela cheia criado na cena " .. S.scene)
      end
    end
  end
  for _, s in ipairs({ pill, handle, arrow, tagbg, tagtxt, tag_scene, selo_scene }) do
    if s then obs.obs_source_release(s) end
  end
  obs.obs_source_release(main)
  selo_layout()
  return true
end

local function selo_stop()
  if not sl.playing then return end
  sl.playing = false
  sl.exit_t = nil
  selo_set_visible(false)
end

local function selo_on() return G.active and S.selo_on end

-- um quadro da animação (dt = segundos desde o quadro anterior)
local function selo_frame(dt)
  local g = sl.geo
  if g == nil then return end
  sl.t = sl.t + dt
  local t, k = sl.t, g.k
  if sl.t < 1.0 then selo_layout(); g = sl.geo; k = g.k end

  local hold = S.selo_secs or 0
  if sl.test and hold <= 0 then hold = 6 end
  if hold > 0 and not sl.exit_t and t >= hold then sl.exit_t = t end

  -- pílula: sobe 40 px, cresce de 0,85 a 1 com "back" e aparece
  local p = clamp(t / 0.45, 0, 1)
  local e = EASINGS.back(p)
  local off = 40 * k * (1 - e)
  local sc = 0.85 + 0.15 * e
  local op = 1 - (1 - p) ^ 2
  if sl.exit_t then
    local q = clamp((t - sl.exit_t) / 0.3, 0, 1)
    off = off + 40 * k * q * q
    op = op * (1 - q)
    if q >= 1 then selo_stop(); return end
  end

  selo_shape_params()

  if sl_changed("main", { g.cx, g.cy + off, sc * 1000 }) then
    with_scene_item(S.scene, SCN_SELO, function(it)
      local pos = obs.vec2(); pos.x = g.cx; pos.y = g.cy + off
      obs.obs_sceneitem_set_pos(it, pos)
      local s2 = obs.vec2(); s2.x = sc; s2.y = sc
      obs.obs_sceneitem_set_scale(it, s2)
    end)
  end
  if sl_changed("op", { op * 1000 }) then selo_set_opacity(op) end

  -- texto do @: revela da esquerda para a direita, começando 0,15 s depois
  local pt = clamp((t - 0.15) / 0.5, 0, 1)
  local crop_r = math.floor(g.tw * (1 - EASINGS.cubic(pt)) + 0.5)
  if sl_changed("crop", { crop_r }) then
    with_scene_item(SCN_SELO, SRC_HANDLE, function(it)
      item_xform(it, g.W / 2 + g.pillx - g.tw / 2, g.H / 2 - g.th / 2, 1, 1, 0, 5, crop_r)
    end)
  end

  -- etiqueta: "pop" 0,6 s depois (0 -> 1,15 -> 1) e pulso a cada 2 s
  local tp = (t - 0.6) / 0.4
  local tsc, trot = 0, 14
  if tp > 0 then
    local u = clamp(tp, 0, 1)
    if u < 0.6 then
      local x = u / 0.6
      tsc = 1.15 * (1 - (1 - x) ^ 2)
    else
      local x = (u - 0.6) / 0.4
      tsc = lerp(1.15, 1, x * x * (3 - 2 * x))
    end
    trot = lerp(14, 6, 1 - (1 - u) ^ 3)
    if tp >= 1 then
      local c = (t - 1.0) % 2.0
      if c < 0.5 then tsc = 1 + 0.03 * math.sin(math.pi * c / 0.5) end
    end
  end
  local tvis = g.tagon and tsc > 0.01
  if sl_changed("tag", { tsc * 1000, trot * 100, tvis and 1 or 0 }) then
    with_scene_item(SCN_SELO, SCN_TAG, function(it)
      obs.obs_sceneitem_set_visible(it, tvis)
      if tvis then item_xform(it, g.W / 2 + g.tagx, g.H / 2, tsc, tsc, trot, 0) end
    end)
  end

  -- seta: entra deslizando da esquerda e "cutuca" o @ a cada 1,2 s
  local at = (t - 1.0) / 0.35
  local ax, avis = 0, g.tagon and at > 0
  if avis then
    local u = clamp(at, 0, 1)
    ax = -30 * k * (1 - u) ^ 3
    if at >= 1 then
      local c = (t - 1.35) % 1.2
      if c < 0.4 then ax = 10 * k * math.sin(math.pi * c / 0.4) end
    end
  end
  if sl_changed("arrow", { ax * 10, avis and 1 or 0 }) then
    with_scene_item(SCN_SELO, SRC_ARROW, function(it)
      obs.obs_sceneitem_set_visible(it, avis)
      if avis then item_xform(it, g.W / 2 + g.arrx + ax, g.H / 2, g.asc, g.asc, 0, 0) end
    end)
  end
end

local function selo_start(test)
  if not selo_on() then return end
  if not selo_ensure() then
    log("Selo: escolha a cena principal no painel (ou use 'Montar cenário completo').")
    return
  end
  sl.t, sl.exit_t, sl.test, sl.last = 0, nil, test and true or false, {}
  selo_layout()
  -- prepara o primeiro quadro (invisível) antes de mostrar o item
  with_scene_item(S.scene, SCN_SELO, function(it)
    item_xform(it, sl.geo.cx, sl.geo.cy + 40 * sl.geo.k, 0.85, 0.85, 0, 0)
  end)
  selo_set_opacity(0)
  sl.playing = true
  selo_frame(0)
  selo_set_visible(true)
end

-- saiu da tela cheia: o selo desce e some
local function selo_leave()
  if sl.playing and not sl.test and not sl.exit_t then sl.exit_t = sl.t end
end

local function build_scenario()
  local cam_ids = IS_WIN and { "dshow_input" } or (IS_MAC and { "macos-avcapture", "av_capture_input_v2", "av_capture_input" } or { "v4l2_input" })
  local scr_ids = IS_WIN and { "monitor_capture" } or (IS_MAC and { "screen_capture", "display_capture" } or { "xshm_input", "pipewire-screen-capture-source", "pipewire-desktop-capture-source" })

  local bg_file = resolve_bg(S.bg_choice, S.bg_image)
  local cam_bg_file = resolve_bg(S.cam_bg_choice, S.cam_bg_image)

  -- 1) Fontes
  local bg = get_or_create_source(SRC_BG, "image_source", function(d) obs.obs_data_set_string(d, "file", bg_file) end)
  local cam_bg = get_or_create_source(SRC_CAM_BG, "image_source", function(d) obs.obs_data_set_string(d, "file", cam_bg_file) end)
  local webcam_name = find_source_by_ids(cam_ids) or SRC_WEBCAM
  local webcam = get_or_create_source(webcam_name, cam_ids[1], function(d)
    if (not IS_WIN) and (not IS_MAC) and S.webcam_device and S.webcam_device ~= "" then
      obs.obs_data_set_string(d, "device_id", S.webcam_device)
      obs.obs_data_set_int(d, "input", 0)
      obs.obs_data_set_int(d, "pixelformat", 1196444237)          -- MJPG
      obs.obs_data_set_int(d, "resolution", 1920 * 65536 + 1080)  -- 1920x1080
      obs.obs_data_set_int(d, "framerate", 65536 + 30)            -- 30 fps
    end
  end)
  local screen_name = find_source_by_ids(scr_ids) or SRC_SCREEN
  local screen = get_or_create_source(screen_name, scr_ids[1], function(d) obs.obs_data_set_bool(d, "capture_cursor", true) end)

  -- 2) Remoção de fundo na webcam (plugin obs-backgroundremoval)
  local bgr_ok = false
  if webcam and S.use_plugin then
    for _, id in ipairs({ "background_removal", "live_backgroundremoval_lite", "backgroundremoval_lite", "background-removal", "obs-backgroundremoval" }) do
      if add_filter(webcam, id, BGR_FILTER_NAME, nil) then bgr_ok = true; break end
    end
  end

  -- 3) Cena da câmera = fundo tech + webcam recortada
  local cam_scene = get_or_create_scene(SCN_CAM)
  local it = add_to_scene(cam_scene, cam_bg); cover_canvas(it); obs.obs_sceneitem_set_order_position(it, 0)
  if webcam then local wi = add_to_scene(cam_scene, webcam); cover_canvas(wi) end

  -- 4) Cena principal = fundo + tela + câmera
  local main = get_or_create_scene(SCN_MAIN)
  local bi = add_to_scene(main, bg); cover_canvas(bi)
  if screen then add_to_scene(main, screen) end
  add_to_scene(main, cam_scene)
  obs.obs_sceneitem_set_order_position(bi, 0)

  -- 5) Liga tudo nas configurações do script
  if G.settings then
    obs.obs_data_set_string(G.settings, "scene", SCN_MAIN)
    obs.obs_data_set_string(G.settings, "camera", SCN_CAM)
    obs.obs_data_set_string(G.settings, "screen", screen_name)
  end
  S.scene, S.camera, S.screen = SCN_MAIN, SCN_CAM, screen_name
  ensure_shape_filter(S.camera)
  ensure_shape_filter(S.screen)
  obs.obs_frontend_set_current_scene(main)

  obs.obs_source_release(bg)
  obs.obs_source_release(cam_bg)
  if webcam then obs.obs_source_release(webcam) end
  if screen then obs.obs_source_release(screen) end
  obs.obs_source_release(cam_scene)
  obs.obs_source_release(main)

  st.last = {}
  go_to_layout(st.layout, true)
  apply_backgrounds()
  selo_ensure()
  if not S.use_plugin then
    log("Cenário montado. Remoção de fundo: use o Gil Studio Matting e escolha 'Gil Studio Cam' na webcam.")
  elseif bgr_ok then
    log("Cenário montado com remoção de fundo.")
  else
    log("Cenário montado. AVISO: plugin de remoção de fundo não encontrado. Instale o 'obs-backgroundremoval' ou o 'Live Background Removal Lite' (veja o README).")
  end
end

local function apply_voice_filters()
  local src = obs.obs_get_source_by_name(S.mic or "")
  if src == nil then log("Escolha o microfone na lista antes de aplicar a voz profissional."); return end
  add_filter(src, "noise_suppress_filter_v2", "Gil Studio - Redução de ruído", function(d)
    obs.obs_data_set_string(d, "method", "rnnoise")
  end)
  -- silencia o ruído que sobra (ventilador, ar-condicionado) quando a pessoa não está falando
  add_filter(src, "noise_gate_filter", "Gil Studio - Portão de ruído", function(d)
    obs.obs_data_set_double(d, "open_threshold", -30.0)
    obs.obs_data_set_double(d, "close_threshold", -38.0)
    obs.obs_data_set_int(d, "attack_time", 25)
    obs.obs_data_set_int(d, "hold_time", 250)
    obs.obs_data_set_int(d, "release_time", 150)
  end)
  add_filter(src, "compressor_filter", "Gil Studio - Compressor", function(d)
    obs.obs_data_set_double(d, "ratio", 4.0)
    obs.obs_data_set_double(d, "threshold", -20.0)
    obs.obs_data_set_int(d, "attack_time", 6)
    obs.obs_data_set_int(d, "release_time", 60)
    obs.obs_data_set_double(d, "output_gain", 3.0)
  end)
  add_filter(src, "limiter_filter", "Gil Studio - Limitador", function(d)
    obs.obs_data_set_double(d, "threshold", -1.5)
    obs.obs_data_set_int(d, "release_time", 60)
  end)
  obs.obs_source_release(src)
  log("Voz profissional aplicada no microfone: " .. S.mic)
end

-- ============================================================================
-- Cenas extras
-- ============================================================================
local function switch_scene(name)
  if not name or name == "" then return end
  local src = obs.obs_get_source_by_name(name)
  if src ~= nil then obs.obs_frontend_set_current_scene(src); obs.obs_source_release(src) end
end

-- As teclas de layout mexem na cena principal: se o OBS estiver em outra cena
-- (ex.: uma "Cena" vazia), volta para a principal, senão a saída fica preta.
local function ensure_main_scene()
  local cur = obs.obs_frontend_get_current_scene()
  local cur_name = cur and obs.obs_source_get_name(cur) or ""
  if cur then obs.obs_source_release(cur) end
  if S.scene and cur_name ~= S.scene then switch_scene(S.scene) end
end

local function layout_key(layout)
  return function()
    ensure_main_scene()
    go_to_layout(layout)
    if layout == "full" then selo_start(false) else selo_leave() end
  end
end

local function toggle_extra_scene()
  local cur = obs.obs_frontend_get_current_scene()
  local cur_name = cur and obs.obs_source_get_name(cur) or ""
  if cur then obs.obs_source_release(cur) end
  if cur_name == S.scene_extra then switch_scene(S.scene) else switch_scene(S.scene_extra) end
end

-- ============================================================================
-- Zoom
-- ============================================================================
local function zoom_toggle()
  st.zoom_on = not st.zoom_on
  if st.zoom_on then
    st.zoom_level = math.max(st.zoom_level, 1.25)
    -- começa o zoom já no lugar do mouse
    local src = obs.obs_get_source_by_name(S.screen or "")
    if src then
      local sw, sh = obs.obs_source_get_base_width(src), obs.obs_source_get_base_height(src)
      local mx, my = mouse_in_source(sw, sh)
      if mx and st.zoom_cur < 1.05 then st.cx, st.cy = mx, my end
      obs.obs_source_release(src)
    end
  end
end

local function zoom_in()
  if not st.zoom_on then zoom_toggle() return end
  st.zoom_level = math.min(6, st.zoom_level + (S.zoom_step or 0.5))
end

local function zoom_out()
  st.zoom_level = st.zoom_level - (S.zoom_step or 0.5)
  if st.zoom_level < 1.2 then st.zoom_level = S.zoom or 2; st.zoom_on = false end
end

-- ============================================================================
-- Atalhos (teclado numérico por padrão)
-- ============================================================================
local HOTKEYS = {
  { "sf_tl", "Gil Studio: câmera canto superior esquerdo", "OBS_KEY_NUM7", layout_key("tl") },
  { "sf_tr", "Gil Studio: câmera canto superior direito", "OBS_KEY_NUM9", layout_key("tr") },
  { "sf_bl", "Gil Studio: câmera canto inferior esquerdo", "OBS_KEY_NUM1", layout_key("bl") },
  { "sf_br", "Gil Studio: câmera canto inferior direito", "OBS_KEY_NUM3", layout_key("br") },
  { "sf_bc", "Gil Studio: câmera embaixo no centro", "OBS_KEY_NUM2", layout_key("bc") },
  { "sf_full", "Gil Studio: câmera em tela cheia", "OBS_KEY_NUM5", layout_key("full") },
  { "sf_split_l", "Gil Studio: lado a lado (câmera à esquerda)", "OBS_KEY_NUM4", layout_key("split_left") },
  { "sf_split_r", "Gil Studio: lado a lado (câmera à direita)", "OBS_KEY_NUM6", layout_key("split_right") },
  { "sf_screen", "Gil Studio: só a tela (esconde câmera)", "OBS_KEY_NUM8", layout_key("screen_only") },
  { "sf_zoom", "Gil Studio: zoom no mouse (liga/desliga)", "OBS_KEY_NUM0", zoom_toggle },
  { "sf_zoom_in", "Gil Studio: aproximar mais", "OBS_KEY_NUMPLUS", zoom_in },
  { "sf_zoom_out", "Gil Studio: afastar", "OBS_KEY_NUMMINUS", zoom_out },
  { "sf_follow", "Gil Studio: travar/seguir o mouse no zoom", "OBS_KEY_NUMPERIOD", function() st.follow = not st.follow end },
  { "sf_shape", "Gil Studio: trocar formato da câmera", "OBS_KEY_NUMSLASH", cycle_shape },
  { "sf_scene", "Gil Studio: alternar cena extra", "OBS_KEY_NUMASTERISK", toggle_extra_scene },
  { "sf_circle", "Gil Studio: câmera circular", nil, function() set_shape("circle") end },
  { "sf_square", "Gil Studio: câmera quadrada", nil, function() set_shape("square") end },
  { "sf_rect", "Gil Studio: câmera retangular", nil, function() set_shape("rect") end },
  { "sf_main", "Gil Studio: ir para a cena principal", nil, function() switch_scene(S.scene) end },
}
local hotkey_ids = {}

local function register_hotkeys(settings)
  local first_time = not obs.obs_data_get_bool(settings, "sf_hotkeys_init")
  for _, h in ipairs(HOTKEYS) do
    local name, desc, key, fn = h[1], h[2], h[3], h[4]
    local id = obs.obs_hotkey_register_frontend(name, desc, function(pressed)
      if pressed and G.active then fn() end
    end)
    hotkey_ids[name] = id
    local arr = obs.obs_data_get_array(settings, name)
    if arr == nil then arr = obs.obs_data_array_create() end
    if first_time and key and obs.obs_data_array_count(arr) == 0 then
      local d = obs.obs_data_create()
      obs.obs_data_set_string(d, "key", key)
      obs.obs_data_array_push_back(arr, d)
      obs.obs_data_release(d)
    end
    obs.obs_hotkey_load(id, arr)
    obs.obs_data_array_release(arr)
  end
  obs.obs_data_set_bool(settings, "sf_hotkeys_init", true)
end

-- ============================================================================
-- Interface do script
-- ============================================================================
function script_description()
  return [[
<h2>Gil Studio <small>v]] .. VERSION .. [[</small></h2>
<p>Layouts animados, câmera em <b>círculo / quadrado / retângulo</b>,
zoom que <b>segue o mouse</b> e atalhos no <b>teclado numérico</b> (Num Lock ligado).</p>
<table cellpadding="3">
<tr><td><b>7 · 9 · 1 · 3</b></td><td>câmera nos cantos</td></tr>
<tr><td><b>2</b></td><td>câmera embaixo no centro</td></tr>
<tr><td><b>5</b></td><td>câmera em tela cheia</td></tr>
<tr><td><b>4 · 6</b></td><td>lado a lado (câmera esq./dir.)</td></tr>
<tr><td><b>8</b></td><td>só a tela</td></tr>
<tr><td><b>0</b></td><td>zoom no mouse liga/desliga</td></tr>
<tr><td><b>+ · −</b></td><td>mais / menos zoom</td></tr>
<tr><td><b>,</b> (ponto)</td><td>travar / seguir o mouse</td></tr>
<tr><td><b>/</b></td><td>trocar formato da câmera</td></tr>
<tr><td><b>*</b></td><td>alternar cena extra</td></tr>
</table>
<p>Primeira vez? Clique em <b>"Montar cenário completo"</b>.<br>
Por <a href="https://gillemosai.com">Gil Lemos · @gillemosai</a></p>
]]
end

local function fill_source_lists(p)
  if p == nil then return end
  local function fill(name, include_scenes, audio_only)
    local list = obs.obs_properties_get(p, name)
    if list == nil then return end
    obs.obs_property_list_clear(list)
    obs.obs_property_list_add_string(list, "— escolha —", "")
    if include_scenes then
      local names = obs.obs_frontend_get_scene_names()
      if names then for _, n in ipairs(names) do obs.obs_property_list_add_string(list, "[cena] " .. n, n) end end
    end
    local srcs = obs.obs_enum_sources()
    if srcs then
      for _, s in ipairs(srcs) do
        local flags = obs.obs_source_get_output_flags(s)
        local is_audio = bit.band(flags, obs.OBS_SOURCE_AUDIO) ~= 0
        local is_video = bit.band(flags, obs.OBS_SOURCE_VIDEO) ~= 0
        if (audio_only and is_audio) or (not audio_only and is_video) then
          local n = obs.obs_source_get_name(s)
          obs.obs_property_list_add_string(list, n, n)
        end
      end
      obs.source_list_release(srcs)
    end
  end
  local function fill_scenes(name)
    local list = obs.obs_properties_get(p, name)
    if list == nil then return end
    obs.obs_property_list_clear(list)
    obs.obs_property_list_add_string(list, "— escolha —", "")
    local names = obs.obs_frontend_get_scene_names()
    if names then for _, n in ipairs(names) do obs.obs_property_list_add_string(list, n, n) end end
  end
  fill_scenes("scene")
  fill("camera", true, false)
  fill("screen", false, false)
  fill_scenes("scene_extra")
  fill("mic", false, true)
end

function script_properties()
  local p = obs.obs_properties_create()

  obs.obs_properties_add_bool(p, "active", "Ativar Gil Studio")

  local setup = p
  obs.obs_properties_add_button(setup, "btn_build", "Montar cenário completo (cenas + fundo + filtros)", function(props, prop)
    build_scenario(); fill_source_lists(props); return true
  end)
  obs.obs_properties_add_bool(setup, "use_plugin", "Usar plugin do OBS para remover o fundo (em vez do Gil Studio Matting)")
  obs.obs_properties_add_text(setup, "webcam_device", "Webcam no Linux (ex.: /dev/video2)", obs.OBS_TEXT_DEFAULT)
  obs.obs_properties_add_list(setup, "scene", "Cena principal", obs.OBS_COMBO_TYPE_LIST, obs.OBS_COMBO_FORMAT_STRING)
  obs.obs_properties_add_list(setup, "camera", "Câmera (fonte ou cena)", obs.OBS_COMBO_TYPE_LIST, obs.OBS_COMBO_FORMAT_STRING)
  obs.obs_properties_add_list(setup, "screen", "Tela / monitor", obs.OBS_COMBO_TYPE_LIST, obs.OBS_COMBO_FORMAT_STRING)
  obs.obs_properties_add_button(setup, "btn_refresh", "Atualizar listas", function(props, prop) fill_source_lists(props); return true end)

  local cam = p
  local shape = obs.obs_properties_add_list(cam, "shape", "Formato da câmera", obs.OBS_COMBO_TYPE_LIST, obs.OBS_COMBO_FORMAT_STRING)
  for _, s in ipairs(SHAPES) do obs.obs_property_list_add_string(shape, SHAPE_LABEL[s], s) end
  obs.obs_properties_add_button(cam, "btn_circle", "Círculo", function() set_shape("circle"); return false end)
  obs.obs_properties_add_button(cam, "btn_square", "Quadrado", function() set_shape("square"); return false end)
  obs.obs_properties_add_button(cam, "btn_rect", "Retângulo", function() set_shape("rect"); return false end)
  local lay = obs.obs_properties_add_list(cam, "layout", "Layout inicial", obs.OBS_COMBO_TYPE_LIST, obs.OBS_COMBO_FORMAT_STRING)
  for _, k in ipairs({ "br", "bl", "tr", "tl", "bc", "full", "split_right", "split_left", "screen_only" }) do
    obs.obs_property_list_add_string(lay, LAYOUT_NAMES[k], k)
  end
  obs.obs_properties_add_float_slider(cam, "pip", "Tamanho da câmera no canto", 0.12, 0.6, 0.01)
  obs.obs_properties_add_int_slider(cam, "margin", "Margem (px)", 0, 200, 1)
  obs.obs_properties_add_int_slider(cam, "radius", "Arredondamento dos cantos (px)", 0, 120, 1)
  obs.obs_properties_add_int_slider(cam, "border", "Borda da câmera (px)", 0, 30, 1)
  if obs.obs_properties_add_color_alpha then
    obs.obs_properties_add_color_alpha(cam, "border_color", "Cor da borda")
  else
    obs.obs_properties_add_color(cam, "border_color", "Cor da borda")
  end
  obs.obs_properties_add_float_slider(cam, "cam_zoom", "Zoom do rosto na câmera", 1.0, 3.0, 0.05)
  obs.obs_properties_add_float_slider(cam, "cam_offset_x", "Ajuste horizontal do rosto", -1.0, 1.0, 0.05)
  obs.obs_properties_add_float_slider(cam, "cam_offset_y", "Ajuste vertical do rosto", -1.0, 1.0, 0.05)
  obs.obs_properties_add_float_slider(cam, "split_ratio", "Lado a lado: largura da tela", 0.5, 0.8, 0.01)

  local anim = p
  obs.obs_properties_add_float_slider(anim, "duration", "Duração da transição (s)", 0.1, 2.0, 0.05)
  local ease = obs.obs_properties_add_list(anim, "easing", "Estilo do movimento", obs.OBS_COMBO_TYPE_LIST, obs.OBS_COMBO_FORMAT_STRING)
  obs.obs_property_list_add_string(ease, "Suave", "cubic")
  obs.obs_property_list_add_string(ease, "Elegante (mais lento nas pontas)", "quint")
  obs.obs_property_list_add_string(ease, "Com mola (passa um pouco e volta)", "back")

  local zoom = p
  obs.obs_properties_add_float_slider(zoom, "zoom", "Zoom inicial", 1.25, 5.0, 0.05)
  obs.obs_properties_add_float_slider(zoom, "zoom_step", "Passo do + / −", 0.1, 1.5, 0.05)
  obs.obs_properties_add_float_slider(zoom, "zoom_speed", "Velocidade do zoom", 1.0, 15.0, 0.5)
  obs.obs_properties_add_float_slider(zoom, "follow_speed", "Suavidade ao seguir o mouse (menor = mais suave)", 1.0, 15.0, 0.5)
  obs.obs_properties_add_int(zoom, "mon_x", "Monitor: posição X (multi-monitor)", -20000, 20000, 1)
  obs.obs_properties_add_int(zoom, "mon_y", "Monitor: posição Y (multi-monitor)", -20000, 20000, 1)
  obs.obs_properties_add_int(zoom, "mon_w", "Monitor: largura real (0 = automático)", 0, 20000, 1)
  obs.obs_properties_add_int(zoom, "mon_h", "Monitor: altura real (0 = automático)", 0, 20000, 1)

  local extra = p
  local l1 = obs.obs_properties_add_list(extra, "bg_choice", "Fundo do cenário (atrás da tela)", obs.OBS_COMBO_TYPE_LIST, obs.OBS_COMBO_FORMAT_STRING)
  for _, f in ipairs(FUNDOS) do obs.obs_property_list_add_string(l1, f[2], f[1]) end
  obs.obs_properties_add_path(extra, "bg_image", "Minha imagem para o cenário", obs.OBS_PATH_FILE,
    "Imagens (*.png *.jpg *.jpeg *.webp *.bmp)", script_path() .. "assets")
  local l2 = obs.obs_properties_add_list(extra, "cam_bg_choice", "Fundo atrás de você (câmera)", obs.OBS_COMBO_TYPE_LIST, obs.OBS_COMBO_FORMAT_STRING)
  for _, f in ipairs(FUNDOS) do obs.obs_property_list_add_string(l2, f[2], f[1]) end
  obs.obs_properties_add_path(extra, "cam_bg_image", "Minha imagem para trás de você", obs.OBS_PATH_FILE,
    "Imagens (*.png *.jpg *.jpeg *.webp *.bmp)", script_path() .. "assets")
  obs.obs_properties_add_int_slider(extra, "cam_bg_blur", "Desfoque do fundo atrás de você", 0, 12, 1)
  obs.obs_properties_add_int_slider(extra, "cam_bg_dark", "Escurecer o fundo atrás de você (%)", 0, 80, 5)
  obs.obs_properties_add_list(extra, "scene_extra", "Cena extra (tecla *)", obs.OBS_COMBO_TYPE_LIST, obs.OBS_COMBO_FORMAT_STRING)
  obs.obs_properties_add_list(extra, "mic", "Microfone", obs.OBS_COMBO_TYPE_LIST, obs.OBS_COMBO_FORMAT_STRING)
  obs.obs_properties_add_button(extra, "btn_voice", "Aplicar voz profissional no microfone", function() apply_voice_filters(); return false end)
  obs.obs_properties_add_button(extra, "btn_remove", "Remover filtros do Gil Studio", function() remove_shape_filters(); return false end)

  local sg = obs.obs_properties_create()
  obs.obs_properties_add_bool(sg, "selo_on", "Mostrar o selo quando a câmera estiver em tela cheia")
  obs.obs_properties_add_text(sg, "selo_handle", "Seu @", obs.OBS_TEXT_DEFAULT)
  obs.obs_properties_add_text(sg, "selo_tag", "Chamada (vazio = sem etiqueta)", obs.OBS_TEXT_DEFAULT)
  obs.obs_properties_add_int(sg, "selo_secs", "Segundos na tela (0 = fica o tempo todo)", 0, 60, 1)
  obs.obs_properties_add_button(sg, "btn_selo", "Testar selo agora", function() selo_start(true); return false end)
  obs.obs_properties_add_group(p, "selo_group", "Selo da tela cheia", obs.OBS_GROUP_NORMAL, sg)

  fill_source_lists(p)
  return p
end

function script_defaults(settings)
  obs.obs_data_set_default_bool(settings, "active", true)
  obs.obs_data_set_default_bool(settings, "use_plugin", false)
  obs.obs_data_set_default_string(settings, "bg_choice", "azul")
  obs.obs_data_set_default_string(settings, "cam_bg_choice", "azul")
  obs.obs_data_set_default_int(settings, "cam_bg_blur", 0)
  obs.obs_data_set_default_int(settings, "cam_bg_dark", 0)
  obs.obs_data_set_default_string(settings, "shape", "circle")
  obs.obs_data_set_default_string(settings, "layout", "br")
  obs.obs_data_set_default_double(settings, "pip", 0.30)
  obs.obs_data_set_default_int(settings, "margin", 40)
  obs.obs_data_set_default_int(settings, "radius", 28)
  obs.obs_data_set_default_int(settings, "border", 5)
  obs.obs_data_set_default_int(settings, "border_color", 0xFFFF8A1E) -- ABGR: azul tech
  obs.obs_data_set_default_double(settings, "cam_zoom", 1.0)
  obs.obs_data_set_default_double(settings, "cam_offset_x", 0.0)
  obs.obs_data_set_default_double(settings, "cam_offset_y", -0.2)
  obs.obs_data_set_default_double(settings, "split_ratio", 0.66)
  obs.obs_data_set_default_double(settings, "duration", 0.6)
  obs.obs_data_set_default_string(settings, "easing", "cubic")
  obs.obs_data_set_default_double(settings, "zoom", 2.0)
  obs.obs_data_set_default_double(settings, "zoom_step", 0.5)
  obs.obs_data_set_default_double(settings, "zoom_speed", 5.0)
  obs.obs_data_set_default_double(settings, "follow_speed", 4.0)
  obs.obs_data_set_default_bool(settings, "selo_on", true)
  obs.obs_data_set_default_string(settings, "selo_handle", "@gillemosai")
  obs.obs_data_set_default_string(settings, "selo_tag", "Segue aí!")
  obs.obs_data_set_default_int(settings, "selo_secs", 6)
end

local function read_settings(settings)
  local gs, gd, gi, gb = obs.obs_data_get_string, obs.obs_data_get_double, obs.obs_data_get_int, obs.obs_data_get_bool
  G.active       = gb(settings, "active")
  S.use_plugin   = gb(settings, "use_plugin")
  S.webcam_device = gs(settings, "webcam_device")
  S.auto_build   = gb(settings, "auto_build")
  S.scene        = gs(settings, "scene")
  S.camera       = gs(settings, "camera")
  S.screen       = gs(settings, "screen")
  S.pip          = gd(settings, "pip")
  S.margin       = gi(settings, "margin")
  S.radius       = gi(settings, "radius")
  S.border       = gi(settings, "border")
  S.border_color = gi(settings, "border_color")
  S.cam_zoom     = gd(settings, "cam_zoom")
  S.cam_offset_x = gd(settings, "cam_offset_x")
  S.cam_offset_y = gd(settings, "cam_offset_y")
  S.split_ratio  = gd(settings, "split_ratio")
  S.duration     = gd(settings, "duration")
  S.easing       = gs(settings, "easing")
  S.zoom         = gd(settings, "zoom")
  S.zoom_step    = gd(settings, "zoom_step")
  S.zoom_speed   = gd(settings, "zoom_speed")
  S.follow_speed = gd(settings, "follow_speed")
  S.mon_x        = gi(settings, "mon_x")
  S.mon_y        = gi(settings, "mon_y")
  S.mon_w        = gi(settings, "mon_w")
  S.mon_h        = gi(settings, "mon_h")
  S.bg_image     = gs(settings, "bg_image")
  S.bg_choice    = gs(settings, "bg_choice")
  S.cam_bg_choice = gs(settings, "cam_bg_choice")
  S.cam_bg_image = gs(settings, "cam_bg_image")
  S.cam_bg_blur  = gi(settings, "cam_bg_blur")
  S.cam_bg_dark  = gi(settings, "cam_bg_dark")
  S.scene_extra  = gs(settings, "scene_extra")
  S.mic          = gs(settings, "mic")
  S.selo_on      = gb(settings, "selo_on")
  S.selo_handle  = gs(settings, "selo_handle")
  S.selo_tag     = gs(settings, "selo_tag")
  S.selo_secs    = gi(settings, "selo_secs")
  local shape    = gs(settings, "shape")
  local layout   = gs(settings, "layout")
  return shape, layout
end

local last_shape_setting, last_layout_setting, last_bg = nil, nil, nil

function script_update(settings)
  G.settings = settings
  local shape, layout = read_settings(settings)
  if not st.zoom_on then st.zoom_level = S.zoom end

  if shape ~= last_shape_setting then st.shape = shape; last_shape_setting = shape end
  if layout ~= last_layout_setting then
    if last_layout_setting == nil then st.layout = layout end
    last_layout_setting = layout
  end
  local bgkey = table.concat({ S.bg_choice or "", S.bg_image or "", S.cam_bg_choice or "", S.cam_bg_image or "",
                               tostring(S.cam_bg_blur), tostring(S.cam_bg_dark) }, "|")
  if bgkey ~= last_bg then last_bg = bgkey; apply_backgrounds() end

  if not selo_on() then
    selo_stop()
  elseif S.scene and S.scene ~= "" then
    selo_ensure()
  end

  if not G.active then
    for _, d in pairs(registry) do d.controlled = false end
    return
  end
  ensure_shape_filter(S.camera)
  ensure_shape_filter(S.screen)
  -- reanima até o novo alvo para você ver a mudança ao vivo
  go_to_layout(st.layout, st.cur == nil)
end

local function on_frontend_event(event)
  if event == obs.OBS_FRONTEND_EVENT_FINISHED_LOADING and selo_on() and not S.auto_build then
    selo_ensure()
  end
  if event == obs.OBS_FRONTEND_EVENT_FINISHED_LOADING and S.auto_build then
    S.auto_build = false
    if G.settings then obs.obs_data_set_bool(G.settings, "auto_build", false) end
    log("Montando o cenário automaticamente...")
    build_scenario()
  end
end

function script_load(settings)
  G.settings = settings
  obs.obs_frontend_add_event_callback(on_frontend_event)
  obs.obs_register_source(shape_info)
  init_mouse()
  register_hotkeys(settings)
  log("v" .. VERSION .. " carregado.")
end

function script_save(settings)
  for name, id in pairs(hotkey_ids) do
    local arr = obs.obs_hotkey_save(id)
    obs.obs_data_set_array(settings, name, arr)
    obs.obs_data_array_release(arr)
  end
end

function script_unload()
  if mouse.close then pcall(mouse.close) end
end

function script_tick(seconds)
  if sl.playing then selo_frame(seconds) end
  if not G.active or st.cur == nil then return end
  if st.anim_t < 1 then
    st.anim_t = math.min(1, st.anim_t + seconds / math.max(0.05, S.duration or 0.6))
    local ease = EASINGS[S.easing or "cubic"] or EASINGS.cubic
    st.cur = lerp_layout(st.from, st.to, ease(st.anim_t))
  end
  apply(seconds)
end
