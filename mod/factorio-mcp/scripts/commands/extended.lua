-- Extended read-only queries (evolution, patches, storage, power, circuits, fluids, bottlenecks, chat ping).
local dispatcher = require("scripts.dispatcher")
local caller = require("scripts.logic.caller")
local params_lib = require("scripts.logic.params")

local function fmt_gps(x, y, surface_name)
  return string.format("[gps=%.0f,%.0f,%s]", x, y, surface_name)
end

local function dir_8(dx, dy)
  if dx == 0 and dy == 0 then return "here" end
  local angle = math.deg(math.atan2(dy, dx))
  if angle < 0 then angle = angle + 360 end
  local dirs = { "E", "SE", "S", "SW", "W", "NW", "N", "NE" }
  local idx = math.floor((angle + 22.5) / 45) % 8 + 1
  return dirs[idx]
end

local function dist(ax, ay, bx, by)
  local dx, dy = ax - bx, ay - by
  return math.sqrt(dx * dx + dy * dy)
end

-- 1. evolution
dispatcher.register("evolution", function(p)
  local surface, _ = caller.center(p)
  local enemy = game.forces["enemy"]
  if not enemy then
    return { surface = surface.name, evolution_factor = 0, evolution_pct = 0 }
  end
  local evo = enemy.get_evolution_factor(surface)
  local by_time = enemy.get_evolution_factor_by_time(surface)
  local by_poll = enemy.get_evolution_factor_by_pollution(surface)
  local by_kill = enemy.get_evolution_factor_by_killing_spawners(surface)
  local tier = "small"
  if evo >= 0.9 then
    tier = "behemoth"
  elseif evo >= 0.5 then
    tier = "big"
  elseif evo >= 0.2 then
    tier = "medium"
  end
  return {
    surface = surface.name,
    evolution_factor = math.floor(evo * 10000 + 0.5) / 10000,
    evolution_pct = math.floor(evo * 1000 + 0.5) / 10,
    by_time = math.floor(by_time * 10000 + 0.5) / 10000,
    by_pollution = math.floor(by_poll * 10000 + 0.5) / 10000,
    by_killing_spawners = math.floor(by_kill * 10000 + 0.5) / 10000,
    biter_tier_hint = tier,
  }
end)

-- 2. find_patches
dispatcher.register("find_patches", function(p)
  local surface, center = caller.center(p)
  local resource = p.resource
  if type(resource) ~= "string" or resource == "" then
    error({ code = "bad_params", message = "resource name is required (e.g. 'crude-oil', 'iron-ore')" })
  end
  local limit = params_lib.int(p, "limit", 10, 1, 30)
  local enemy_radius = params_lib.number(p, "enemy_radius", 80)
  if enemy_radius < 0 or enemy_radius > 256 then
    error({ code = "bad_params", message = "enemy_radius must be between 0 and 256" })
  end

  local ents = surface.find_entities_filtered({ type = "resource", name = resource })
  local clusters = {}
  local cluster_list = {}
  local cell_size = 48

  for _, e in ipairs(ents) do
    if e.valid then
      local gx = math.floor(e.position.x / cell_size)
      local gy = math.floor(e.position.y / cell_size)
      local key = gx .. "," .. gy
      local c = clusters[key]
      if not c then
        c = {
          sx = 0,
          sy = 0,
          count = 0,
          amount = 0,
          fluid = (e.prototype.resource_category == "basic-fluid" or e.prototype.infinite_resource),
        }
        clusters[key] = c
        cluster_list[#cluster_list + 1] = c
      end
      c.sx = c.sx + e.position.x
      c.sy = c.sy + e.position.y
      c.count = c.count + 1
      c.amount = c.amount + (e.amount or 0)
    end
  end

  local results = {}
  for _, c in ipairs(cluster_list) do
    local cx = c.sx / c.count
    local cy = c.sy / c.count
    local d = dist(cx, cy, center.x, center.y)
    results[#results + 1] = {
      cx = cx,
      cy = cy,
      distance = math.floor(d + 0.5),
      direction = dir_8(cx - center.x, cy - center.y),
      count = c.count,
      amount = c.amount,
      fluid = c.fluid,
    }
  end

  table.sort(results, function(a, b) return a.distance < b.distance end)

  local out = {}
  local n = math.min(limit, #results)
  for i = 1, n do
    local r = results[i]
    local enemies_nearby = 0
    if enemy_radius > 0 then
      enemies_nearby = surface.count_entities_filtered({
        position = { x = r.cx, y = r.cy },
        radius = enemy_radius,
        force = "enemy",
      })
    end
    local entry = {
      gps = fmt_gps(r.cx, r.cy, surface.name),
      distance = r.distance,
      direction = r.direction,
      amount = r.amount,
      fluid = r.fluid,
      enemies_nearby = enemies_nearby,
    }
    if r.fluid then
      entry.wells = r.count
      entry.avg_yield_pct = math.floor((r.amount / math.max(1, r.count)) / 3000)
    else
      entry.tiles = r.count
    end
    out[#out + 1] = entry
  end

  return {
    surface = surface.name,
    resource = resource,
    from = fmt_gps(center.x, center.y, surface.name),
    enemy_radius = enemy_radius,
    total_patches = #results,
    patches = out,
  }
end)


-- 4. power_headroom
dispatcher.register("power_headroom", function(p)
  local force = caller.force(p)
  local surface, _ = caller.center(p)

  local generators = surface.find_entities_filtered({
    force = force,
    type = { "generator", "solar-panel", "fusion-generator" },
  })
  local by_name = {}
  local max_kw = 0
  for _, g in ipairs(generators) do
    if g.valid then
      by_name[g.name] = (by_name[g.name] or 0) + 1
      local ok, per_tick = pcall(function()
        return g.prototype.get_max_energy_production(g.quality)
      end)
      if ok and type(per_tick) == "number" then
        -- Factorio energy is Joules per tick (60 ticks/sec) -> kW = per_tick * 60 / 1000
        max_kw = max_kw + (per_tick * 60 / 1000)
      end
    end
  end

  local boilers = surface.find_entities_filtered({
    force = force,
    type = { "boiler", "reactor" },
  })
  local fuel_empty = {}
  local total_boilers = 0
  for _, b in ipairs(boilers) do
    if b.valid then
      total_boilers = total_boilers + 1
      local burner = b.burner
      if burner then
        local inv = burner.inventory
        local has_fuel = (inv and not inv.is_empty()) or (burner.remaining_burning_fuel > 0)
        if not has_fuel then
          fuel_empty[#fuel_empty + 1] = {
            name = b.name,
            gps = fmt_gps(b.position.x, b.position.y, surface.name),
          }
        end
      end
    end
  end

  -- Current production from first electric pole on surface (main network)
  local poles = surface.find_entities_filtered({ force = force, type = "electric-pole", limit = 1 })
  local produced_kw = 0
  local window = defines.flow_precision_index.five_seconds
  if #poles > 0 and poles[1].valid then
    local stats = poles[1].electric_network_statistics
    if stats then
      for name, _ in pairs(stats.output_counts) do
        produced_kw = produced_kw + (stats.get_flow_count({ name = name, category = "output", precision_index = window }) * 60 / 1000)
      end
    end
  end

  local util_pct = (max_kw > 0) and (math.floor((produced_kw / max_kw) * 1000 + 0.5) / 10) or 0
  local empty_sample = {}
  for i = 1, math.min(10, #fuel_empty) do empty_sample[i] = fuel_empty[i] end

  return {
    surface = surface.name,
    generators = by_name,
    max_capacity_kw = math.floor(max_kw * 10 + 0.5) / 10,
    current_produced_kw = math.floor(produced_kw * 10 + 0.5) / 10,
    headroom_kw = math.floor(math.max(0, max_kw - produced_kw) * 10 + 0.5) / 10,
    utilization_pct = util_pct,
    boilers_and_reactors_total = total_boilers,
    boilers_out_of_fuel = #fuel_empty,
    out_of_fuel_examples = empty_sample,
  }
end)


local statuses = require("scripts.statuses")

-- 5. circuits
dispatcher.register("circuits", function(p)
  local force = caller.force(p)
  local surface, center = caller.center(p)
  local radius = params_lib.number(p, "radius", 32)
  if radius <= 0 or radius > 96 then
    error({ code = "bad_params", message = "radius must be between 1 and 96" })
  end
  local limit = params_lib.int(p, "limit", 20, 1, 50)

  local ents = surface.find_entities_filtered({
    position = { x = center.x, y = center.y },
    radius = radius,
    force = force,
  })

  local seen_networks = {}
  local networks = {}
  local devices = {}

  local function read_signals(net)
    local sigs = {}
    if not net or not net.signals then return sigs end
    for _, s in ipairs(net.signals) do
      if s.count ~= 0 then
        sigs[#sigs + 1] = {
          name = s.signal.name,
          type = s.signal.type or "item",
          count = s.count,
        }
      end
    end
    table.sort(sigs, function(a, b) return math.abs(a.count) > math.abs(b.count) end)
    local top = {}
    for i = 1, math.min(15, #sigs) do top[i] = sigs[i] end
    return top
  end

  for _, e in ipairs(ents) do
    if e.valid then
      local ok_r, red = pcall(function() return e.get_circuit_network(defines.wire_connector_id.circuit_red) end)
      local ok_g, green = pcall(function() return e.get_circuit_network(defines.wire_connector_id.circuit_green) end)
      red = ok_r and red or nil
      green = ok_g and green or nil
      if red or green then
        if red and not seen_networks[red.network_id] then
          seen_networks[red.network_id] = true
          networks[#networks + 1] = {
            network_id = red.network_id,
            wire = "red",
            signals = read_signals(red),
          }
        end
        if green and not seen_networks[green.network_id] then
          seen_networks[green.network_id] = true
          networks[#networks + 1] = {
            network_id = green.network_id,
            wire = "green",
            signals = read_signals(green),
          }
        end
        if #devices < limit then
          devices[#devices + 1] = {
            name = e.name,
            type = e.type,
            gps = fmt_gps(e.position.x, e.position.y, surface.name),
            red_network_id = red and red.network_id or nil,
            green_network_id = green and green.network_id or nil,
          }
        end
      end
    end
  end

  return {
    surface = surface.name,
    center = fmt_gps(center.x, center.y, surface.name),
    radius = radius,
    network_count = #networks,
    networks = networks,
    connected_devices = devices,
  }
end)

-- 6. fluids
dispatcher.register("fluids", function(p)
  local force = caller.force(p)
  local surface, center = caller.center(p)
  local radius = params_lib.number(p, "radius", 48)
  if radius <= 0 or radius > 128 then
    error({ code = "bad_params", message = "radius must be between 1 and 128" })
  end
  local limit = params_lib.int(p, "limit", 15, 1, 40)

  local ents = surface.find_entities_filtered({
    position = { x = center.x, y = center.y },
    radius = radius,
    force = force,
    type = { "pipe", "pipe-to-ground", "storage-tank", "pump", "offshore-pump", "boiler", "assembling-machine", "generator" },
  })

  local segments = {}
  local seg_list = {}
  local empty_tanks = {}

  for _, e in ipairs(ents) do
    if e.valid and e.fluidbox and #e.fluidbox > 0 then
      local fb = e.fluidbox
      for idx = 1, #fb do
        local ok_id, seg_id = pcall(function() return fb.get_fluid_segment_id(idx) end)
        local ok_c, content = pcall(function() return fb[idx] end)
        local ok_cap, cap = pcall(function() return fb.get_capacity(idx) end)
        local key = (ok_id and seg_id) and tostring(seg_id) or ("entity_" .. tostring(e.unit_number) .. "_" .. idx)
        local seg = segments[key]
        if not seg then
          seg = {
            segment_id = ok_id and seg_id or nil,
            fluid = nil,
            amount = 0,
            capacity = 0,
            temp_sum = 0,
            temp_cnt = 0,
            entities = 0,
            sample_gps = fmt_gps(e.position.x, e.position.y, surface.name),
          }
          segments[key] = seg
          seg_list[#seg_list + 1] = seg
        end
        seg.entities = seg.entities + 1
        if ok_cap and type(cap) == "number" then
          seg.capacity = seg.capacity + cap
        end
        if ok_c and content then
          seg.fluid = seg.fluid or content.name
          seg.amount = seg.amount + (content.amount or 0)
          if content.temperature then
            seg.temp_sum = seg.temp_sum + content.temperature
            seg.temp_cnt = seg.temp_cnt + 1
          end
        elseif e.type == "storage-tank" and #empty_tanks < 10 then
          empty_tanks[#empty_tanks + 1] = fmt_gps(e.position.x, e.position.y, surface.name)
        end
      end
    end
  end

  table.sort(seg_list, function(a, b) return a.entities > b.entities end)
  local out = {}
  for i = 1, math.min(limit, #seg_list) do
    local s = seg_list[i]
    local fill_pct = (s.capacity > 0) and (math.floor((s.amount / s.capacity) * 1000 + 0.5) / 10) or 0
    local avg_temp = (s.temp_cnt > 0) and (math.floor((s.temp_sum / s.temp_cnt) * 10 + 0.5) / 10) or nil
    out[#out + 1] = {
      segment_id = s.segment_id,
      fluid = s.fluid or "empty",
      amount = math.floor(s.amount + 0.5),
      capacity = math.floor(s.capacity + 0.5),
      fill_pct = fill_pct,
      avg_temperature = avg_temp,
      entities = s.entities,
      gps = s.sample_gps,
    }
  end

  return {
    surface = surface.name,
    center = fmt_gps(center.x, center.y, surface.name),
    radius = radius,
    total_segments = #seg_list,
    segments = out,
    empty_storage_tanks = empty_tanks,
  }
end)

-- 7. bottleneck
dispatcher.register("bottleneck", function(p)
  local force = caller.force(p)
  local surface, _ = caller.center(p)
  local item = p.item
  if type(item) ~= "string" or item == "" then
    error({ code = "bad_params", message = "item name is required (e.g. 'electronic-circuit', 'iron-plate')" })
  end
  local limit = params_lib.int(p, "limit", 10, 1, 30)

  local machines = surface.find_entities_filtered({
    force = force,
    type = { "assembling-machine", "furnace" },
  })

  local status_counts = {}
  local starved_examples = {}
  local total_producers = 0
  local recipes_seen = {}

  for _, m in ipairs(machines) do
    if m.valid then
      local ok_r, rec = pcall(function() return m.get_recipe() end)
      if ok_r and rec and rec.products then
        local makes_item = false
        for _, prod in ipairs(rec.products) do
          if prod.name == item then
            makes_item = true
            break
          end
        end
        if makes_item then
          total_producers = total_producers + 1
          recipes_seen[rec.name] = (recipes_seen[rec.name] or 0) + 1
          local st = statuses.name(m.status) or "unknown"
          status_counts[st] = (status_counts[st] or 0) + 1
          if st ~= "working" and #starved_examples < limit then
            local missing = {}
            if rec.ingredients then
              local inv = m.get_inventory(defines.inventory.assembling_machine_input)
                or m.get_inventory(defines.inventory.furnace_source)
              for _, ing in ipairs(rec.ingredients) do
                if ing.type == "item" and inv then
                  local have = inv.get_item_count(ing.name)
                  if have < ing.amount then
                    missing[#missing + 1] = ing.name
                  end
                end
              end
            end
            starved_examples[#starved_examples + 1] = {
              machine = m.name,
              recipe = rec.name,
              status = st,
              gps = fmt_gps(m.position.x, m.position.y, surface.name),
              missing_ingredients = missing,
            }
          end
        end
      end
    end
  end

  local prod_per_min, cons_per_min = 0, 0
  local ok_ps, ps = pcall(function() return force.get_item_production_statistics(surface) end)
  if ok_ps and ps then
    local win = defines.flow_precision_index.one_minute
    prod_per_min = math.floor(ps.get_flow_count({ name = item, category = "input", precision_index = win }) * 60 + 0.5)
    cons_per_min = math.floor(ps.get_flow_count({ name = item, category = "output", precision_index = win }) * 60 + 0.5)
  end

  return {
    surface = surface.name,
    item = item,
    total_producers = total_producers,
    recipes = recipes_seen,
    status_counts = status_counts,
    produced_per_min_1m = prod_per_min,
    consumed_per_min_1m = cons_per_min,
    net_per_min_1m = prod_per_min - cons_per_min,
    problem_machines = starved_examples,
  }
end)

-- 8. exec_summary
dispatcher.register("exec_summary", function(p)
  local force = caller.force(p)
  local surface, center = caller.center(p)

  -- Research summary
  local researched, total_tech = 0, 0
  for _, t in pairs(force.technologies) do
    total_tech = total_tech + 1
    if t.researched then researched = researched + 1 end
  end
  local cur_tech = force.current_research
  local research = {
    current = cur_tech and cur_tech.name or nil,
    progress_pct = cur_tech and (math.floor(force.research_progress * 1000 + 0.5) / 10) or 0,
    researched = researched,
    total = total_tech,
  }

  -- Evolution summary
  local enemy = game.forces["enemy"]
  local evo = enemy and enemy.get_evolution_factor(surface) or 0
  local tier = "small"
  if evo >= 0.9 then tier = "behemoth"
  elseif evo >= 0.5 then tier = "big"
  elseif evo >= 0.2 then tier = "medium" end

  -- Power summary
  local generators = surface.find_entities_filtered({ force = force, type = { "generator", "solar-panel", "fusion-generator" } })
  local max_kw = 0
  for _, g in ipairs(generators) do
    if g.valid then
      local ok, pt = pcall(function() return g.prototype.get_max_energy_production(g.quality) end)
      if ok and type(pt) == "number" then max_kw = max_kw + (pt * 60 / 1000) end
    end
  end
  local produced_kw = 0
  local poles = surface.find_entities_filtered({ force = force, type = "electric-pole", limit = 1 })
  if #poles > 0 and poles[1].valid and poles[1].electric_network_statistics then
    local stats = poles[1].electric_network_statistics
    local win = defines.flow_precision_index.five_seconds
    for name, _ in pairs(stats.output_counts) do
      produced_kw = produced_kw + (stats.get_flow_count({ name = name, category = "output", precision_index = win }) * 60 / 1000)
    end
  end
  local util_pct = (max_kw > 0) and (math.floor((produced_kw / max_kw) * 1000 + 0.5) / 10) or 0

  -- Machine health overview
  local machines = surface.find_entities_filtered({ force = force, type = { "assembling-machine", "furnace", "mining-drill", "lab" } })
  local m_total, m_working, m_problem = 0, 0, 0
  local problem_by_recipe = {}
  for _, m in ipairs(machines) do
    if m.valid then
      m_total = m_total + 1
      local st = statuses.name(m.status) or "unknown"
      if st == "working" then
        m_working = m_working + 1
      elseif st ~= "full_output" and st ~= "no_minable_resources" then
        m_problem = m_problem + 1
        local ok_r, rec = pcall(function() return m.get_recipe() end)
        local key = (ok_r and rec and rec.name) or m.name
        problem_by_recipe[key] = (problem_by_recipe[key] or 0) + 1
      end
    end
  end
  local top_problems = {}
  for k, v in pairs(problem_by_recipe) do top_problems[#top_problems + 1] = { target = k, stalled_machines = v } end
  table.sort(top_problems, function(a, b) return a.stalled_machines > b.stalled_machines end)
  local top3 = {}
  for i = 1, math.min(5, #top_problems) do top3[i] = top_problems[i] end

  return {
    surface = surface.name,
    tick = game.tick,
    playtime_hours = math.floor((game.tick / 216000) * 100 + 0.5) / 100,
    center = fmt_gps(center.x, center.y, surface.name),
    research = research,
    evolution = {
      evolution_pct = math.floor(evo * 1000 + 0.5) / 10,
      biter_tier_hint = tier,
    },
    power = {
      current_produced_kw = math.floor(produced_kw * 10 + 0.5) / 10,
      max_capacity_kw = math.floor(max_kw * 10 + 0.5) / 10,
      headroom_kw = math.floor(math.max(0, max_kw - produced_kw) * 10 + 0.5) / 10,
      utilization_pct = util_pct,
    },
    machines = {
      total = m_total,
      working = m_working,
      stalled = m_problem,
      top_stalled = top3,
    },
  }
end)
