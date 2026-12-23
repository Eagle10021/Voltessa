// Energy flow of the power-split hybrid. Data: stream "ecvtData" (lua/vehicle/powertrain/ecvtGearbox.lua).
// The gears use the Prius tooth counts (sun 30, planets 23, ring 78) and all turn at the same fraction of real speed.
angular.module('beamng.apps')
.directive('hybridPowerFlow', [function () {
  var SUN = 30, PLANET = 23, RING = 78
  var MODULE = 2.1                       // px of pitch diameter per tooth
  var FRAME = 66                         // ms between redraws, every redraw costs the game frame time
  var SLOWDOWN = 8000                    // 8000 real rpm are shown as one turn per second
  var RAD = 180 / Math.PI
  var C = { engine: '#ffa552', mg1: '#6fb7ff', mg2: '#63dba8', battery: '#ffd866', off: '#4a525e', text: '#eef2f6', dim: '#9aa6b4', panel: '#1a2029' }
  var GX = 250, GY = 170                 // gearset centre

  // outline of a gear, the first tooth points along +x
  function gearPath (teeth, inner) {
    var r = teeth * MODULE / 2, add = MODULE * 0.95, ded = MODULE * 1.15
    var tip = inner ? r - add : r + add, root = inner ? r + ded : r - ded
    var p = Math.PI * 2 / teeth, d = ''
    for (var i = 0; i < teeth; i++) {
      var a = i * p
      ;[[root, -0.32], [tip, -0.14], [tip, 0.14], [root, 0.32]].forEach(function (k, n) {
        d += (i || n ? 'L' : 'M') + (k[0] * Math.cos(a + k[1] * p)).toFixed(2) + ' ' + (k[0] * Math.sin(a + k[1] * p)).toFixed(2)
      })
    }
    return d + 'Z'
  }
  function circle (r) { return 'M' + r + ' 0A' + r + ' ' + r + ' 0 1 0 ' + (-r) + ' 0A' + r + ' ' + r + ' 0 1 0 ' + r + ' 0Z' }

  function box (id, x, y, w, h, title, color) {
    return '<g><rect data-id="' + id + 'Box" x="' + x + '" y="' + y + '" width="' + w + '" height="' + h + '" rx="12" fill="' + C.panel + '" stroke="' + color + '" stroke-width="2.5"/>' +
      '<text x="' + (x + w / 2) + '" y="' + (y + 21) + '" class="t" data-id="' + id + 'T" fill="' + color + '">' + title + '</text>' +
      '<text data-id="' + id + 'A" x="' + (x + w / 2) + '" y="' + (y + 43) + '" class="v"></text>' +
      '<text data-id="' + id + 'B" x="' + (x + w / 2) + '" y="' + (y + 60) + '" class="s"></text></g>'
  }
  function flow (id, d, color) {
    return '<path d="' + d + '" fill="none" stroke="#2c343f" stroke-width="12" stroke-linecap="round"/>' +
      '<path data-id="' + id + '" d="' + d + '" fill="none" stroke="' + color + '" stroke-width="6" stroke-linecap="round" stroke-dasharray="2 14" opacity="0"/>'
  }

  // temperature rows at the top right: label, bar and reading; rows 0-3 (EV: motor, battery, air)
  var TEMP_ROWS = [62, 81, 100, 119]
  function tempRow (i) {
    var y = TEMP_ROWS[i]
    return '<g data-id="tRow' + i + '"><text data-id="tL' + i + '" x="430" y="' + y + '" text-anchor="start" font-size="13" fill="' + C.dim + '"></text>' +
      '<rect x="492" y="' + (y - 10) + '" width="76" height="10" rx="5" fill="#2c343f"/>' +
      '<rect data-id="tBar' + i + '" x="492" y="' + (y - 10) + '" width="0" height="10" rx="5" fill="' + C.mg2 + '"/>' +
      '<text data-id="tV' + i + '" x="620" y="' + (y + 1) + '" text-anchor="end" font-size="16" font-weight="700" fill="' + C.text + '"></text></g>'
  }

  function markup () {
    var ringR = RING * MODULE / 2, orbit = (SUN + PLANET) * MODULE / 2, planets = '', arms = ''
    for (var i = 0; i < 4; i++) {
      var a = i * Math.PI / 2
      arms += '<line x1="0" y1="0" x2="' + orbit * Math.cos(a) + '" y2="' + orbit * Math.sin(a) + '"/>'
      planets += '<g data-id="planet' + i + '"><path d="' + gearPath(PLANET) + '" fill="#c9d1da"/><circle cx="14" r="2.6" fill="#1a2029"/></g>'
    }
    return '<svg viewBox="0 0 640 450" style="width:100%;height:100%;display:block" font-family="\'Noto Sans\',\'Open Sans\',sans-serif" text-anchor="middle">' +
      '<style>.t{font-size:14px;font-weight:700}.v{font-size:20px;font-weight:700;fill:' + C.text + '}.s{font-size:13px;fill:' + C.dim + '}</style>' +
      '<rect width="640" height="450" rx="18" fill="#0c1016" fill-opacity="0.86"/>' +
      '<text data-id="state" x="20" y="31" text-anchor="start" font-size="20" font-weight="700" fill="' + C.text + '"></text>' +
      '<text data-id="why" x="20" y="53" text-anchor="start" class="s"></text>' +
      '<text data-id="gear" x="620" y="31" font-size="20" font-weight="700" text-anchor="end" fill="' + C.text + '"></text>' +
      '<text data-id="driveMode" x="592" y="30" font-size="15" font-weight="700" text-anchor="end"></text>' +
      tempRow(0) + tempRow(1) + tempRow(2) + tempRow(3) +
      '<text x="20" y="76" text-anchor="start" class="s"><tspan data-id="loss"></tspan><tspan data-id="cond" font-weight="700"></tspan></text>' +
      '<g data-id="hyA">' + flow('fEngine', 'M134 170L160 170', C.engine) +
      flow('fRing', 'M340 170L446 170', C.mg2) + '</g>' +
      flow('fWheels', 'M454 170L536 170', C.text) +
      '<g data-id="hyS" style="display:none">' + flow('fGen', 'M134 170L250 170L250 290', C.engine) + '</g>' +
      '<g data-id="hyR" style="display:none">' + flow('fRearB', 'M438 397L576 397L576 366', C.battery) + flow('fRear', 'M576 290L576 266', C.mg2) +
      box('rear', 524, 292, 104, 70, 'REAR MOTOR', C.mg2) + '</g>' +
      '<g data-id="hyB">' + flow('fMg1m', 'M250 262L250 290', C.mg1) + flow('fMg1', 'M314 325L350 325', C.mg1) + '</g>' +
      flow('fMg2m', 'M450 290L450 180', C.mg2) +
      flow('fMg2', 'M350 325L386 325', C.mg2) +
      flow('fBattery', 'M350 372L350 333', C.battery) +
      '<circle cx="350" cy="325" r="7" fill="' + C.battery + '"/><circle cx="450" cy="170" r="7" fill="' + C.mg2 + '"/>' +
      '<g data-id="hyC">' + box('engine', 20, 132, 110, 76, 'ENGINE', C.engine) +
      box('mg1', 190, 292, 120, 70, 'MG1 \u00b7 sun', C.mg1) + '</g>' +
      box('mg2', 390, 292, 120, 70, 'MG2 \u00b7 ring', C.mg2) +
      '<g data-id="hyD" transform="translate(' + GX + ' ' + GY + ')">' +
        '<circle r="' + (ringR + 9) + '" fill="#11161d"/>' +
        '<g data-id="ring"><path fill-rule="evenodd" fill="' + C.mg2 + '" d="' + circle(ringR + 9) + gearPath(RING, true) + '"/><circle cx="' + (ringR + 5.5) + '" r="2.4" fill="#11161d"/></g>' +
        planets +
        '<g data-id="carrier" stroke="' + C.engine + '" stroke-width="9" stroke-linecap="round">' + arms + '</g>' +
        '<g data-id="sun"><path d="' + gearPath(SUN) + '" fill="' + C.mg1 + '"/><circle cx="21" r="3" fill="#11161d"/><circle r="7" fill="#11161d"/></g>' +
      '</g>' +
      '<g transform="translate(580 170)"><circle r="40" fill="#20262f" stroke="#59636f" stroke-width="9"/><g data-id="wheel" stroke="#9aa6b4" stroke-width="5" stroke-linecap="round"><path d="M0 0V-27M0 0L25.7 -8.3M0 0L15.9 21.8M0 0L-15.9 21.8M0 0L-25.7 -8.3"/></g><circle r="7" fill="#9aa6b4"/></g>' +
      '<text data-id="wheelsA" x="580" y="242" class="v"></text><text x="580" y="260" class="s">at the wheels</text>' +
      '<rect x="270" y="374" width="154" height="46" rx="10" fill="' + C.panel + '" stroke="' + C.battery + '" stroke-width="2.5"/><rect x="426" y="388" width="6" height="18" rx="2" fill="' + C.battery + '"/>' +
      '<rect data-id="charge" x="275" y="379" width="0" height="36" rx="6" fill="' + C.battery + '" opacity="0.35"/>' +
      '<text data-id="batteryA" x="347" y="404" class="v"></text><text data-id="batteryB" x="347" y="438" class="s"></text>' +
      '<g text-anchor="start"><text x="20" y="312" class="s"><tspan data-id="evLabel">Electric driving</tspan></text><text data-id="ev" x="20" y="334" class="v"></text>' +
      '<text x="20" y="366" class="s">Recovered by braking</text><text data-id="regen" x="20" y="388" class="v"></text></g>' +
      '<g data-id="evOnly" text-anchor="start" style="display:none"><text x="20" y="120" class="s">Energy left</text><text data-id="stored" x="20" y="160" font-size="38" font-weight="700" fill="' + C.battery + '"></text>' +
        '<text x="20" y="200" class="s">Average use</text><text data-id="use" x="20" y="224" class="v"></text><text x="230" y="200" class="s">Range</text><text data-id="range" x="230" y="224" class="v"></text></g>' +
      '<g data-id="hyE" text-anchor="start" class="s" font-size="13"><text x="20" y="104" fill="' + C.engine + '">carrier = engine</text></g>' +
      '</svg>' +
      '<div data-id="none" style="position:absolute;left:0;top:0;right:0;bottom:0;display:flex;align-items:center;justify-content:center;text-align:center;border-radius:12px;background:rgba(12,16,22,0.9);color:#9aa6b4;font-size:14px;padding:12px">Waiting for a vehicle with the Hybrid e-CVT transmission</div>'
  }

  function kw (v) { v = Math.abs(v); return (v < 9.95 ? v.toFixed(1) : v.toFixed(0)) + ' kW' }
  function rpm (v) { v = Math.round(v / 10) * 10; return (v === 0 ? 0 : v) + ' rpm' }
  function deg (v) { return Math.round(v) + '\u00b0C' }
  // why the drive gives less than usual, in plain words
  // bar length and colour of a temperature: blue when cold, green in range, orange when hot
  var SCALES = { motor: [-20, 160, 120], battery: [-20, 60, 45], air: [-25, 45, 35] }
  function tempColor (t, kind) { return t < 5 ? '#6fb7ff' : t > SCALES[kind][2] ? '#ff9f43' : '#63dba8' }
  var LIMITS = { motor: 'Motor hot: power limited until it cools', battery: 'Battery too hot or cold: power limited', regen: 'Cold battery: less braking energy recovered' }

  // one line in plain words about what the power split is doing
  function explain (d) {
    if (d.electric) {
      if (!d.ready) return ['Off', 'Ignition is off']
      if (d.mg2Power < -0.5) return ['Regenerating', 'The wheels turn the motor, which fills the battery']
      return d.mg2Power > 0.5 ? ['Driving', 'One motor, one gear, power straight from the battery'] : ['Ready', 'Nothing running, nothing used']
    }
    var moving = Math.abs(d.speed) > 0.5
    if (!d.ready) return ['Off', 'Ignition is off']
    if (d.mode === 'park' || (!moving && !d.engineOn)) return d.engineOn ? ['Charging', 'Engine turns MG1 to fill the battery'] : ['Ready', 'Engine off, no fuel used']
    if (d.gridPower > 1) return ['Holding back', 'Battery takes what it can, ' + kw(d.gridPower) + ' goes to the brake resistors']
    if (d.series) {
      if (d.wheelPower < -0.5 && d.batteryPower < -0.5) return ['Regenerating', 'The wheels turn the motors, which fill the battery']
      if (!d.engineOn) return ['Electric', 'Traction motors run from the battery']
      if (!d.engineFiring) return ['Starting engine', 'The generator cranks the engine']
      return d.batteryPower > 2 ? ['Pulling', 'Generator and battery feed the motors together'] : d.batteryPower < -2 ? ['Generating', 'The generator feeds the motors and the battery'] : ['Generating', 'The generator feeds the motors']
    }
    if (d.wheelPower < -0.5 && d.batteryPower < -0.5) return ['Regenerating', 'The wheels turn MG2, which fills the battery']
    if (!d.engineOn) return ['EV', d.rearPower > 0.5 ? 'MG2 in front and the rear motor share the work' : 'MG2 drives from the battery, MG1 spins freely']
    if (!d.engineFiring) return ['Starting engine', 'MG1 cranks the engine through the planets']
    var electric = d.enginePower > 1 ? Math.min(Math.max(-d.mg1Power / d.enginePower, 0), 1) : 0
    var split = Math.round((1 - electric) * 100) + '% of engine power to the wheels, ' + Math.round(electric * 100) + '% via MG1'
    if (d.mg1Power > 0.5) return ['Hybrid', 'Overdrive: MG1 helps while MG2 makes its electricity']
    if (d.batteryPower > 2) return ['Hybrid boost', split]
    if (d.batteryPower < -2) return ['Hybrid + charging', split]
    return ['Hybrid', split]
  }

  return {
    template: '<div style="position:relative;width:100%;height:100%;background:transparent"></div>',
    replace: true,
    restrict: 'EA',
    link: function (scope, element) {
      'use strict'
      var streams = ['ecvtData']
      StreamsManager.add(streams)
      var root = element[0]
      root.innerHTML = markup()
      var el = {}
      Array.prototype.forEach.call(root.querySelectorAll('[data-id]'), function (n) { el[n.getAttribute('data-id')] = n })
      var orbit = (SUN + PLANET) * MODULE / 2
      var data = null, seen = 0, shown = null, frame = 0, last = 0, fresh = false
      var sun = 0, carrier = 0, wheel = 0
      var flows = { fEngine: 0, fRing: 0, fWheels: 0, fMg1m: 0, fMg2m: 0, fMg1: 0, fMg2: 0, fBattery: 0, fGen: 0, fRearB: 0, fRear: 0 }, offsets = {}

      function set (id, text) { if (el[id].textContent !== text) el[id].textContent = text }
      var drawn = {}
      // touching an element with an unchanged value would still cause a redraw
      function attr (id, name, value) { var key = id + name; if (drawn[key] !== value) { drawn[key] = value; el[id].setAttribute(name, value) } }
      function turn (id, angle, extra) { attr(id, 'transform', (extra || '') + 'rotate(' + (angle * RAD).toFixed(1) + ')') }

      var electricView = null
      function view (electric) {
        if (electric === electricView) return
        electricView = electric
        ;['hyA', 'hyB', 'hyC', 'hyD', 'hyE'].forEach(function (id) { el[id].style.display = electric ? 'none' : '' })
        el.evOnly.style.display = electric ? '' : 'none'
        set('mg2T', electric ? 'MOTOR' : 'MG2 \u00b7 ring')
        set('evLabel', electric ? 'Driven' : 'Electric driving')
      }
      // diesel-electric: no gearset, the engine line goes straight to the generator
      var seriesView = false, rearView = false
      function layout (d) {
        var series = !!d.series, rear = d.rearPower != null
        if (series !== seriesView) {
          seriesView = series
          ;['hyA', 'hyD', 'hyE'].forEach(function (id) { el[id].style.display = series ? 'none' : '' })
          el.hyS.style.display = series ? '' : 'none'
          set('mg1T', series ? 'GENERATOR' : 'MG1 \u00b7 sun'); set('mg2T', series ? 'TRACTION' : 'MG2 \u00b7 ring')
        }
        if (rear !== rearView) { rearView = rear; el.hyR.style.display = rear ? '' : 'none' }
      }
      function values (d) {
        view(!!d.electric)
        if (!d.electric) layout(d)
        var e = explain(d)
        set('state', e[0]); set('why', d.limited && LIMITS[d.limited] ? LIMITS[d.limited] : e[1])
        attr('why', 'fill', d.limited ? '#ff9f43' : C.dim)
        if (d.batteryTemp != null) {
          var rows = d.electric ? [['Motor', d.motorTemp, 'motor'], ['Battery', d.batteryTemp, 'battery'], ['Air', d.ambient, 'air']]
            : [['MG1', d.mg1Temp, 'motor'], ['MG2', d.mg2Temp, 'motor'], ['Battery', d.batteryTemp, 'battery'], ['Air', d.ambient, 'air']]
          for (var i = 0; i < 4; i++) {
            var r = rows[i]
            el['tRow' + i].style.display = r ? '' : 'none'
            if (!r || r[1] == null) continue
            var sc = SCALES[r[2]], share = Math.min(Math.max((r[1] - sc[0]) / (sc[1] - sc[0]), 0.04), 1)
            set('tL' + i, r[0]); set('tV' + i, deg(r[1]))
            attr('tBar' + i, 'width', (76 * share).toFixed(1)); attr('tBar' + i, 'fill', tempColor(r[1], r[2]))
            // the battery row shows the conditioner at work
            attr('tL' + i, 'fill', r[2] === 'battery' && d.conditioning ? (d.conditioning === 'cooling' ? '#6fb7ff' : '#ff9f43') : C.dim)
          }
          set('loss', 'Losses ' + kw(d.losses || 0) + '  Accessories ' + kw(d.accessories || 0))
          set('cond', d.conditioning ? '  Conditioner ' + d.conditioning + ' ' + kw(d.conditionPower || 0) : '')
          attr('cond', 'fill', d.conditioning === 'cooling' ? '#6fb7ff' : '#ff9f43')
        }
        var modes = { ev: ['EV', C.mg2], hold: ['HOLD', C.mg1], charge: ['CHARGE', C.engine], auto: ['AUTO', C.dim] }, dm = modes[d.driveMode]
        // electric only is on hold while the battery is low
        set('driveMode', (dm ? dm[0] + (d.driveMode === 'ev' && d.batteryLow ? ' (battery low)' : '') : '') + (d.brakeMode ? (dm ? ' \u00b7 B' : 'B') : ''))
        attr('driveMode', 'fill', dm ? dm[1] : C.dim)
        set('gear', d.sport && d.mode === 'drive' ? 'S' : String(d.mode || '').charAt(0).toUpperCase())
        if (!d.electric) set('engineA', d.engineFiring ? kw(d.enginePower) : 'Off'); if (!d.electric) set('engineB', rpm(Math.max(d.engineRPM, 0)))
        var gen = function (p) { return p < -0.1 ? 'making, ' : p > 0.1 ? 'using, ' : '' }
        if (!d.electric) set('mg1A', kw(d.mg1Power))
        if (!d.electric) set('mg1B', gen(d.mg1Power) + rpm(Math.abs(d.mg1RPM)))
        set('mg2A', kw(d.mg2Power)); set('mg2B', gen(d.mg2Power) + rpm(Math.abs(d.ringRPM)))
        set('wheelsA', kw(d.wheelPower + (d.rearWheelPower || 0)))
        if (d.rearPower != null) { set('rearA', kw(d.rearPower)); set('rearB', d.rearTemp != null ? gen(d.rearPower) + deg(d.rearTemp) : '') }
        set('batteryA', Math.round(d.charge * 100) + '%')
        set('batteryB', d.batteryPower > 0.2 ? 'giving ' + kw(d.batteryPower) : d.batteryPower < -0.2 ? 'charging ' + kw(d.batteryPower) : 'resting')
        attr('charge', 'width', (144 * Math.min(Math.max(d.charge, 0), 1)).toFixed(1))
        if (d.electric) {
          set('ev', (d.distance / 1000).toFixed(1) + ' km')
          set('stored', d.stored.toFixed(1) + ' kWh')
          set('use', d.consumption > 0 ? d.consumption.toFixed(1) + ' kWh/100 km' : 'measuring')
          set('range', d.consumption > 0 ? Math.round(d.stored / d.consumption * 100) + ' km' : '-')
        } else set('ev', Math.round(d.electricShare * 100) + '%')
        set('regen', d.recovered < 1000 ? Math.round(d.recovered) + ' Wh' : (d.recovered / 1000).toFixed(2) + ' kWh')
        attr('engineBox', 'stroke', d.engineFiring ? C.engine : C.off)
        // positive runs along the drawn direction of the line
        flows.fWheels = d.wheelPower; flows.fMg2m = d.mg2Power; flows.fMg2 = d.mg2Power; flows.fBattery = d.batteryPower
        if (d.electric) { flows.fEngine = flows.fRing = flows.fMg1 = flows.fMg1m = 0; return }
        flows.fEngine = d.engineFiring ? d.enginePower : d.engineOn ? -2 : 0
        flows.fMg1m = -d.mg1Power; flows.fMg1 = -d.mg1Power
        flows.fRing = d.wheelPower - d.mg2Power
        flows.fGen = flows.fEngine
        flows.fRearB = flows.fRear = d.rearPower || 0
        flows.fBattery = d.batteryPower - (d.rearPower || 0)
      }

      function animate () {
        var now = performance.now()
        if (fresh) { fresh = false; values(data) }
        var dt = Math.min((now - last) / 1000, 0.1); last = now
        var live = data && now - seen < 1500
        if (live !== shown) { shown = live; el.none.style.display = live ? 'none' : 'flex' }
        if (!live) return
        var k = Math.PI * 2 / SLOWDOWN * dt
        if (!data.electric) { sun += data.mg1RPM * k; carrier += data.engineRPM * k }
        wheel += data.speed * 0.35 * dt
        turn('sun', sun); turn('carrier', carrier); turn('wheel', wheel)
        // the ring follows from the other two, so the teeth always mesh
        turn('ring', carrier - (sun - carrier) * SUN / RING + Math.PI / RING)
        for (var i = 0; i < 4; i++) {
          var at = carrier + i * Math.PI / 2
          turn('planet' + i, at + Math.PI + Math.PI / PLANET - (sun - at) * SUN / PLANET,
            'translate(' + (orbit * Math.cos(at)).toFixed(2) + ' ' + (orbit * Math.sin(at)).toFixed(2) + ')')
        }
        for (var id in flows) {
          var p = flows[id], size = Math.abs(p), on = size > 0.3
          attr(id, 'opacity', on ? 1 : 0)
          if (!on) continue
          offsets[id] = ((offsets[id] || 0) - (p > 0 ? 1 : -1) * (14 + 16 * Math.sqrt(Math.min(size, 60))) * dt) % 16
          attr(id, 'stroke-dashoffset', offsets[id].toFixed(1))
          attr(id, 'stroke-width', (4 + Math.min(Math.sqrt(size), 8) * 0.8).toFixed(1))
        }
      }

      scope.$on('streamsUpdate', function (event, s) {
        if (!s || !s.ecvtData) return
        data = s.ecvtData; seen = performance.now(); fresh = true
      })
      scope.$on('VehicleFocusChanged', function () { data = null; fresh = false })
      frame = setInterval(animate, FRAME)
      scope.$on('$destroy', function () { clearInterval(frame); StreamsManager.remove(streams) })
    }
  }
}])
