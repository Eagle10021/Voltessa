-- Power-split hybrid transaxle (planetary e-CVT).
--
-- Engine on the planet carrier, MG1 on the sun gear, ring gear geared to the wheels together with MG2.
--   speeds : (1 + rho) * carrier = rho * sun + ring          rho = sun teeth / ring teeth
--   torques: ring gets 1 / (1 + rho) of the engine torque, MG1 holds back rho / (1 + rho)
-- There is no belt, clutch or torque converter: MG1 sets the engine speed, MG2 fills in whatever
-- torque the driver asked for, and a small battery covers the difference.

local lights = require("ecvt/lights")
local electric = require("ecvt/electric")

local M = {}

M.outputPorts = {[1] = true}
M.deviceCategories = {gearbox = true, clutchlike = true}
M.requiredExternalInertiaOutputs = {1}

local max = math.max
local min = math.min
local abs = math.abs
local sqrt = math.sqrt
local floor = math.floor

local rpmToAV = 0.104719755
local avToRPM = 9.549296596425384

local function approach(value, target, step)
  return value + min(max(target - value, -step), step)
end

local function updateVelocity(device, dt)
  device.inputAV = device.parent.outputAV1
end

local function updateTorque(device, dt)
  local engine = device.parent
  local ring = device.outputAV1
  local carrier = engine.outputAV1
  local mode = device.mode

  --MG1 holds the engine at its target speed and absorbs whatever torque the engine makes
  local carrierTorque = 0
  --a stopped engine is held by its own friction
  if mode ~= "neutral" and (device.targetAV > 0 or abs(carrier) > 8) then
    local wanted = (engine.combustionTorque or 0) + device.governorGain * (carrier - device.targetAV)
    --cranking may only use part of the battery power, the rest is kept for the wheels
    local crankLimit = min(device.crankTorque, max(device.dischargeLimit * 0.4, 2500) / max(carrier, 20))
    carrierTorque = min(max(wanted, -crankLimit), device.maxCarrierTorque * device.mg1Derate)
  end
  device.torqueDiff = carrierTorque

  local ringShare = carrierTorque * device.ringCoef
  --with the ring locked by the park pawl the sun speed follows from a standing ring
  local sun = (carrier - ring * device.ringCoef) / device.sunCoef
  --MG1 power is positive while it generates; its losses come off what it delivers either way
  local mg1Power = carrierTorque * device.sunCoef * sun
  local mg1Electric = mg1Power
  if device.mg1 then
    local heat, inverter = electric.motorLoss(device.mg1, carrierTorque * device.sunCoef, sun, device.ready)
    mg1Electric = mg1Power - heat - inverter
    device.mg1Heat = device.mg1Heat + heat * dt
  end

  --driver demand, traction control acts on the drive part only
  local factor = min(electrics.values.throttleFactor or 1, engine.throttleFactor or 1)
  device.ringTorque = approach(device.ringTorque, device.driveTorque + device.dragTorque, device.torqueSlew * dt)
  --only the pedal is smoothed, a cut for a slipping wheel acts at once
  local ringTorque = device.ringTorque * device.driveTorque > 0 and device.ringTorque * factor or device.ringTorque
  if device.driveTorque == 0 and ringTorque * ring < 0 then
    --electric braking eases off before the tires lose the road
    ringTorque = ringTorque * (electrics.values.ecvtRegenFactor or 1)
  end
  --The traction control of the game measures wheel slip only while the engine throttle is open. With the engine off
  --MG2 does the driving, so its demand is shown there. The engine sets its own value again on every step.
  engine.throttle = max(engine.throttle or 0, device.driveDemand)

  local mg2Torque = 0
  if mode == "drive" or mode == "reverse" then
    local strongest = device.mg2MaxTorque * device.mg2Derate * (1 + (device.launchBoost or 0))
    --a motor on the rear axle has taken its part of the battery already
    local rearElectric = device.rear and device.rear.electricPower or 0
    mg2Torque = min(max(ringTorque - ringShare, -strongest), strongest)
    local speed = max(abs(ring), 5)
    if mg2Torque * ring >= 0 then
      local available = max(device.dischargeLimit + mg1Electric - max(rearElectric, 0), 0)
      local limit = device.mg2 and electric.torqueForPower(device.mg2, ring, available) or available * device.motorEfficiency / speed
      mg2Torque = min(max(mg2Torque, -limit), limit)
    else
      local limit = max(device.chargeLimit - mg1Electric + min(rearElectric, 0), 0) / device.motorEfficiency / speed
      mg2Torque = min(max(mg2Torque, -limit), limit)
    end
  end

  local mg2Power = mg2Torque * ring
  local mg2Electric = mg2Power
  if device.mg2 then
    local heat, inverter = electric.motorLoss(device.mg2, mg2Torque, ring, device.ready)
    mg2Electric = mg2Power + heat + inverter
    device.mg2Heat = device.mg2Heat + heat * dt
  else
    mg2Electric = mg2Power > 0 and mg2Power / device.motorEfficiency or mg2Power * device.motorEfficiency
  end
  if device.rear then
    device.rear.driveFactor = factor
    device.rear.regenFactor = electrics.values.ecvtRegenFactor or 1
  end
  local batteryPower = mg2Electric - mg1Electric + (device.rear and device.rear.electricPower or 0)
  if device.gridMax > 0 then
    --what the battery can not take on a long descent is burned in the brake resistors, as on a locomotive
    device.gridPower = max(-batteryPower - device.packLimit, 0)
    batteryPower = batteryPower + device.gridPower
  end
  device.spentEnergy = device.spentEnergy + batteryPower * dt
  device.batteryPower = batteryPower
  device.mg1Electric = mg1Electric
  device.mg2Electric = mg2Electric
  device.mg1AV = sun
  device.mg2Torque = mg2Torque

  if mode == "park" then
    if abs(ring) < 100 then
      device.parkEngaged = 1
    end
    device.parkClutchAngle = min(max(device.parkClutchAngle + ring * dt, -device.maxParkClutchAngle), device.maxParkClutchAngle)
    device.outputTorque1 = -(device.parkClutchAngle * device.parkLockSpring + device.parkLockDamp * ring) * device.parkEngaged
  elseif mode == "neutral" then
    device.outputTorque1 = 0
  else
    local friction = (device.friction * min(max(ring, -1), 1) + device.dynamicFriction * ring) * device.wearFrictionCoef * device.damageFrictionCoef
    device.outputTorque1 = (ringShare + mg2Torque - friction) * device.lockCoef
  end
end

--Sizes motors and battery for the vehicle, values given in the jbeam data win.
--Torques are derived from the acceleration they should give, so the same unit fits a small car and a bus.
local function sizeComponents(device)
  local data = device.jbeamData
  local engine = device.parent
  local mass = 0
  --the real weight of this configuration, the jbeam value is only the middle of the model range
  for _, node in pairs(v and v.data and v.data.nodes or {}) do
    mass = mass + (tonumber(node.nodeWeight) or 0)
  end
  local tonnes = (mass > 200 and mass or data.vehicleWeight or 1450) / 1000
  device.tonnes = tonnes
  local radius, count = 0, 0
  for _, wheel in pairs(wheels.wheels or {}) do
    if wheel.radius and wheel.radius > 0 then
      radius = radius + wheel.radius
      count = count + 1
    end
  end
  radius = count > 0 and radius / count or 0.32
  device.wheelRadius = radius
  --ring torque for one m/s^2
  local unit = tonnes * 1000 * radius / max(abs(device.finalRatio), 0.5)

  local engineTorque, enginePower = 0, 0
  local best = device.torqueData
  for rpm = 0, floor(engine.maxRPM or 6000), 50 do
    enginePower = max(enginePower, (best and best[rpm + 1] or 0) * rpm * rpmToAV)
  end
  --Hybrid versions of ordinary petrol engines run the Atkinson cycle: more efficient, about 13 % less torque (RAV4 203 hp,
  --RAV4 Hybrid engine 176 hp). Diesel, boosted and sports engines keep their full output.
  local boosted = engine.turbocharger and engine.turbocharger.isExisting or engine.supercharger and engine.supercharger.isExisting
  local ordinary = (engine.requiredEnergyType or "gasoline") == "gasoline" and not boosted and enginePower < 125000 * tonnes
  device.engineTune = data.engineTune or ordinary and 0.87 or 1
  enginePower = 0
  for rpm = 0, floor(engine.maxRPM or 6000), 50 do
    local torque = (best and best[rpm + 1] or 0) * device.engineTune
    engineTorque = max(engineTorque, torque)
    enginePower = max(enginePower, torque * rpm * rpmToAV)
  end
  engineTorque = max(engineTorque, 40)

  local heavy = 1 / (1 + tonnes / (tonnes > 4 and 14 or 8))
  local launch = min((4.4 + 9.5 * enginePower / 1000 / (tonnes * 1000)) * heavy, 6)
  --plug-in hybrids carry a stronger MG2 for driving without the engine
  launch = device.plugIn and launch * 1.2 or launch
  --a sport or race hybrid battery part (motorTune) brings a stronger MG2 and a battery that gives more
  local tune = min(max(data.motorTune or 1, 0.5), 3)
  launch = launch * tune
  device.maxCarrierTorque = data.mg1MaxTorque and data.mg1MaxTorque / device.sunCoef or engineTorque * 1.35
  device.crankTorque = data.crankTorque or max(engineTorque * 0.5, 60)
  device.mg2MaxTorque = data.mg2MaxTorque or data.wheelTorque and data.wheelTorque / max(abs(device.finalRatio), 0.5) or unit * launch
  device.maxRingTorque = data.maxRingTorque or device.mg2MaxTorque + engineTorque * device.ringCoef * 0.6
  device.maxReverseTorque = data.maxReverseTorque or device.mg2MaxTorque * 0.8
  --about 0.35 g on cars (0.2 g on heavy vehicles) once the brake pedal asks for that much, the pads add the rest
  device.maxRegenTorque = data.maxRegenTorque or data.wheelTorque and device.mg2MaxTorque * 0.5 or unit * (tonnes > 4 and 2 or 3.5)
  device.gridMax = (data.gridPower or 0) * 1000
  device.coastTorque = data.coastTorque or unit * 0.22
  device.creepTorque = data.creepTorque or unit * 0.38
  device.slewScale = max((data.wheelTorque and device.mg2MaxTorque * 0.5 or unit * launch) / 420, 0.2)

  local size = tonnes ^ 0.8
  --strong enough to drive normally without any help from the engine
  local boost = max(min((device.plugIn and 78 or 36) * size * 1000, enginePower * (device.plugIn and 1.1 or 0.6)), (device.plugIn and 40 or 22) * size * 1000)
  if tonnes > 4 then
    --buses and trucks: a plug-in climbs on its battery alone, a regular hybrid adds less than half
    boost = min(boost, enginePower * (device.plugIn and 1 or 0.45))
  end
  --engine and battery together stay within the range of real hybrid buses and trucks
  device.systemPowerMax = data.motorPower and data.motorPower * 1000 or tonnes > 4 and enginePower * (device.plugIn and 1.5 or 1.3) or math.huge
  device.batteryPowerMax = data.batteryPower and data.batteryPower * 1000 or boost * tune
  device.batteryChargeMax = (data.batteryChargePower or (device.plugIn and 60 or 30) * size) * 1000
  --wheel power a regular hybrid covers without its engine at the target charge, 17 kW for a 1.4 t car
  device.electricPower = data.electricPower and data.electricPower * 1000 or min(13 * size * 1000, device.batteryPowerMax * 0.6)
  device.chargeScale = size / 1.35

  --The motor-generators as loss and heat models. MG2 is described at the ring gear (its own reduction included),
  --MG1 at the sun gear; both reach their full torque up to about a third of their top speed.
  local ringTop = (data.mg2MaxRPM or 14000) * rpmToAV / device.mg2Reduction
  local sunTorque = device.maxCarrierTorque * device.sunCoef
  local ambient = electric.ambient()
  device.mg2 = electric.newMotor(data.motorPower and data.motorPower * 1000 or device.mg2MaxTorque * ringTop * 0.33, device.mg2MaxTorque, ringTop, ambient)
  device.mg1 = electric.newMotor(sunTorque * device.mg1MaxAV * 0.33, sunTorque, device.mg1MaxAV, ambient)
  device.size = electric.size(tonnes)
  device.pack = nil

  local idle = engine.idleRPM or 800
  device.engineMinRPM = data.engineMinRPM or max(idle * 1.25, 700)
  device.fireAV = (data.engineFireRPM or min(idle * 0.85, 700)) * rpmToAV
  device.revRate = data.revRate or 380 * min(max((engine.maxRPM or 6500) / 7000, 0.3), 1.4)
  --the engine inertia already includes the part this gearbox adds
  device.governorGain = data.governorGain or max((engine.inertia or 0.2) * 15, 0.5)
  device.linkSpeed = data.speedLinkSpeed or (tonnes > 4 and 16 or 28)
end

--lowest engine speed that makes a given power while staying at an efficient load
local function buildOperatingLine(device)
  local engine = device.parent
  local best
  for _, curve in pairs(engine:getTorqueData().curves or {}) do
    if curve.torque and (not best or (curve.priority or 0) > (best.priority or 0)) then
      best = curve
    end
  end
  device.torqueData = best and best.torque
  sizeComponents(device)
  device.engineTorque = {}
  device.operatingLine = {}
  device.enginePeakPower = 0
  device.enginePeakRPM = engine.maxRPM or 6000
  local minRPM = device.engineMinRPM
  local maxRPM = min(engine.maxRPM or 6000, 12000)
  if not best then
    return
  end
  for rpm = 0, maxRPM, 50 do
    local torque = min((best.torque[rpm + 1] or 0) * device.engineTune, device.maxCarrierTorque * 0.95)
    device.engineTorque[rpm / 50] = torque
    local power = torque * rpm * rpmToAV
    if power > device.enginePeakPower then
      device.enginePeakPower = power
      device.enginePeakRPM = rpm
    end
  end
  device.idlePower = (device.engineTorque[floor(minRPM / 50)] or 0) * 0.12 * minRPM * rpmToAV
  local rpm = minRPM
  for kW = 0, floor(device.enginePeakPower / 1000) do
    --load rises towards full throttle only for the last part of the power range, and little power is made at a light
    --load: pulling hard close to idle speed drones
    local share = kW * 1000 / device.enginePeakPower
    local load = (0.78 + 0.22 * share * share) * min(0.2 + 5 * share, 1)
    while rpm < device.enginePeakRPM and (device.engineTorque[floor(rpm / 50)] or 0) * load * rpm * rpmToAV < kW * 1000 do
      rpm = rpm + 50
    end
    device.operatingLine[kW] = rpm
  end
  --Everyday speed limit: the lowest speed that gives normal acceleration for this weight (27 kW per tonne, a Prius
  --at 3000 rpm), but never above the efficient band, which ends at about 58 % of the peak power speed (slow diesels 62 %)
  local bandEnd = device.enginePeakRPM * (device.enginePeakRPM < 3200 and 0.62 or 0.58)
  local wantedPower = min(27 * device.tonnes * 1000, device.enginePeakPower * 0.95)
  local needed = minRPM
  while needed < bandEnd and (device.engineTorque[floor(needed / 50)] or 0) * 0.92 * needed * rpmToAV < wantedPower do
    needed = needed + 50
  end
  device.quietRPM = min(max(min(needed, bandEnd) * device.quietFactor, minRPM * 1.1), device.enginePeakRPM)
  device.quietPower = (device.engineTorque[floor(device.quietRPM / 50)] or 0) * device.quietRPM * rpmToAV * 0.92
end

local function operatingRPM(device, power)
  local line = device.operatingLine
  local kW = max(power, 0) / 1000
  local low = min(floor(kW), #line)
  local high = min(low + 1, #line)
  local a = line[low] or device.engineMinRPM
  local b = line[high] or a
  return a + (b - a) * min(kW - low, 1)
end

local function stateOfCharge(device)
  if device.battery and device.battery.energyCapacity > 0 then
    return device.battery.storedEnergy / device.battery.energyCapacity
  end
  return 0
end

--decides when the engine runs, how much power it makes and how fast it turns
--Shares the pedal and the electric braking with a motor on the rear axle, if there is one. Pulling away the back does
--up to 40 %, at speed next to nothing, and more again as soon as the front wheels slip.
local function splitAxles(device, drive, drag, direction, effective, speed, active, dt)
  device.rearDrive = 0
  local rear = device.rear
  if not rear then
    return drive, drag
  end
  if not rear.motor then
    rear:size(device.tonnes or 1.4, device.wheelRadius or 0.32, device.jbeamData.rearMotorTune or device.jbeamData.motorTune)
  end
  --torque at the ring gear that one Nm of the rear motor stands for
  local step = abs(rear.cumulativeGearRatio) / max(abs(device.finalRatio), 0.1)
  local fade = min(max((speed - 8) / 14, 0), 1)
  local wanted = 0.4 - 0.35 * fade
  local front, back = abs(device.outputAV1) / max(abs(device.finalRatio), 0.1), abs(rear.outputAV1) / max(abs(rear.cumulativeGearRatio), 0.1)
  local slip = (front - back) / (2 + 0.08 * back)
  wanted = min(max(wanted + 0.5 * min(max(slip - 0.25, 0), 1) - 0.4 * min(max(-slip - 0.25, 0), 1), 0), 0.7)
  device.rearShare = device.rearShare + min(max(wanted - device.rearShare, -2 * dt), 4 * dt)

  rear.powered = active
  if not active then
    rear.driveTorque, rear.dragTorque = 0, 0
    return drive, drag
  end
  rear.dischargeLimit = device.dischargeLimit * 0.6
  rear.chargeLimit = device.chargeLimit * 0.4
  local av = max(abs(rear.outputAV1), 5)
  local able = rear.maxTorque * rear.motor.derate
  local driving = min(drive * device.rearShare / step, able, min(rear.maxPower, rear.dischargeLimit * 0.9) / av)
  rear.driveTorque = driving * direction
  --the front gives up what the back takes over, but adds everything it has when the pedal is floored
  device.rearDrive = driving * step
  local kept = drive - device.rearDrive * (1 - effective)
  local braking = min(abs(drag) * 0.3 / step, able, min(rear.maxPower, rear.chargeLimit) / av)
  rear.dragTorque = drag < 0 and -braking or braking
  return kept, drag - rear.dragTorque * step
end

local function updateGFX(device, dt)
  local engine = device.parent
  local values = electrics.values

  if device.batteryPower < 0 and device.regenRequest > 0 then
    device.recoveredEnergy = device.recoveredEnergy - device.batteryPower * dt
  end
  local travelled = abs(electrics.values.wheelspeed or 0) * dt
  device.tripDistance = device.tripDistance + travelled
  if device.isElectric then
    device.electricDistance = device.electricDistance + travelled
  end

  --accessories, battery heat and its cooling also come out of the battery; temperatures follow the losses
  device.ready = (electrics.values.ignitionLevel or 0) > 1
  if device.battery and not device.pack then
    local kWh = device.battery.energyCapacity / 3600000
    local ambient = electric.ambient()
    --plug-ins have a liquid-cooled, heated pack like an EV; regular hybrids an air-cooled one
    device.pack = electric.newBattery(kWh, device.batteryPowerMax, device.plugIn and "ev" or "hybrid", device.plugIn and min(max(ambient, 10), 35) or ambient)
    electric.conditioner(device.pack, v.data[device.battery.name or "hybridBattery"] or v.data.hybridBattery)
    electric.startConditioned(device.pack, ambient)
    device.ambient = ambient
  end
  if device.pack and device.mg2 then
    device.ambientTimer = device.ambientTimer + dt
    if device.ambientTimer >= 1 then
      device.ambientTimer = 0
      device.ambient = electric.ambient()
    end
    local pack = device.pack
    --cabin heat comes from the engine, except for a plug-in driving electrically
    local heating = device.plugIn and not device.engineOn
    device.accessories = device.ready and electric.accessoryPower(device.ambient, device.size, heating) or 0
    local terminal = device.batteryPower + device.accessories + pack.thermalPower
    local cells = electric.batteryLoss(pack, terminal)
    device.spentEnergy = device.spentEnergy + (device.accessories + pack.thermalPower + cells) * dt
    device.batteryDraw = terminal + cells
    device.losses = cells + (device.mg1Heat + device.mg2Heat) / max(dt, 1e-6)
    electric.stepMotor(device.mg1, device.mg1Heat, dt, device.ambient, device.ready)
    electric.stepMotor(device.mg2, device.mg2Heat, dt, device.ambient, device.ready)
    local rear = device.rear
    if rear and rear.motor then
      device.losses = device.losses + rear.heat / max(dt, 1e-6)
      electric.stepMotor(rear.motor, rear.heat, dt, device.ambient, device.ready)
      rear.heat = 0
    end
    device.mg1Heat, device.mg2Heat = 0, 0
    electric.stepBattery(pack, cells * dt, dt, device.ambient, device.ready)
    device.mg1Derate, device.mg2Derate = device.mg1.derate, device.mg2.derate
    electrics.values.evMotorTemp = max(device.mg1.temperature, device.mg2.temperature)
    electrics.values.evBatteryTemp = pack.temperature
    electrics.values.evAuxPower = (device.accessories + pack.thermalPower) * 0.001
  end

  if device.battery then
    local battery = device.battery
    battery.storedEnergy = min(max(battery.storedEnergy - device.spentEnergy, 0), battery.energyCapacity)
  end
  device.spentEnergy = 0

  local soc = stateOfCharge(device)
  device.soc = soc
  local pack = device.pack
  device.dischargeLimit = device.batteryPowerMax * min(max((soc - 0.06) / 0.06, 0), 1) * (pack and pack.dischargeDerate or 1)
  --short charge pulses go well above the steady rate, as with real packs: a harder brake pedal lets more in (up to twice),
  --the extra heat comes through the pack's resistance
  local pulse = 1 + min(max(values.brake_input or values.brake or 0, 0), 1)
  device.chargeLimit = device.batteryChargeMax * pulse * min(max((1 - soc) / 0.04, 0), 1) * (pack and pack.chargeDerate or 1)
  device.packLimit = device.chargeLimit
  device.chargeLimit = device.chargeLimit + device.gridMax
  --launch mode releases extra battery power and motor torque for a few seconds
  local boost = device.launchBoost or 0
  device.dischargeLimit = device.dischargeLimit * (1 + 1.3 * boost)
  device.limited = pack and ((device.mg2Derate < 0.98 or device.mg1Derate < 0.98) and "motor" or pack.dischargeDerate < 0.98 and "battery" or pack.chargeDerate < 0.6 and "regen") or nil

  local ignition = (values.ignitionLevel or 0) > 1
  local pedal = ignition and min(max(values.throttle or 0, 0), 1) or 0
  local sport = device.sportMode
  --a truck that can pull 60 t has far more torque than it needs empty, so its pedal starts gently
  local effective = pedal ^ (device.series and (sport and 1 or 1.3) or sport and 0.7 or 0.9)
  local ring = device.outputAV1
  local ringSpeed = abs(ring)
  local speed = abs(values.wheelspeed or 0)
  local direction = device.mode == "reverse" and -1 or 1
  local moving = device.mode == "drive" or device.mode == "reverse"

  --a reset or a restart puts the engine back to its full output
  if engine.outputTorqueState == 1 then
    engine.outputTorqueState = device.engineTune or 1
  end

  --a plug-in drives on its battery down to the limit and is a regular hybrid from there on, at that charge
  if device.plugIn then
    device.depleted = soc < device.chargeFloor + (device.depleted and 0.08 or 0)
  end
  --the driver's choice (controller/ecvt/driveMode.lua): hold and charge drive as a regular hybrid at another charge
  local driveMode = device.plugIn and device.driveMode or "auto"
  local holding, filling = driveMode == "hold", driveMode == "charge"
  local chargeGoal = device.chargeTarget
  if holding then
    device.heldCharge = device.heldCharge or min(max(soc, chargeGoal), 0.9)
    chargeGoal = device.heldCharge
  elseif filling then
    chargeGoal = max(chargeGoal, 0.8)
  end
  local sustaining = device.depleted or not device.plugIn or holding or filling
  --a compressor on the engine needs it running until the air tank is full again
  local air = false
  for _, compressor in ipairs(device.compressors) do
    air = air or (compressor.pressureTank ~= nil and compressor.engaged)
  end
  --electric only: the engine is out of the game until the battery is low; a multiplayer copy follows its owner instead
  local electricOnly = driveMode == "ev" and not device.depleted and not air and device.netEngineOn == nil
  --how far the charge is off its target, -1 is the point where the engine has to run
  local balance = min(max((soc - chargeGoal) / device.chargeBand, -1), 1)
  --a fuller battery lets the motor do more alone, an emptier one calls the engine earlier
  local electricShare = balance > 0 and 0.62 + 0.3 * balance or 0.62 * (1 + 0.8 * balance)
  local electricPower = max(device.electricPower * (1 + 0.8 * balance), electricShare * device.dischargeLimit * device.motorEfficiency)

  --driver demand at the ring gear
  local engineUsable = ignition and not engine.isDisabled and not engine.isBroken and device.enginePeakPower > 0 and not electricOnly
  local engineMax = engineUsable and device.enginePeakPower or 0
  local drive, drag = 0, 0
  if moving and ignition then
    if device.mode == "reverse" then
      drive = effective * min(device.maxReverseTorque, device.batteryPowerMax / max(ringSpeed, 5))
    else
      local full = min(device.maxRingTorque * (1 + boost), min(engineMax + device.dischargeLimit * device.motorEfficiency, device.systemPowerMax * (1 + 1.3 * boost)) / max(ringSpeed, 5))
      if sport then
        drive = effective * full
      else
        --most of the pedal travel asks for what the motor can do alone, the last part adds the engine
        local help = (device.engineOn or device.depleted or not device.plugIn) and min(device.quietPower, engineMax) or 0
        local power = device.dischargeLimit * device.motorEfficiency + help
        if device.plugIn then
          power = min(power, device.batteryPowerMax)
        end
        local normal = min(device.mg2MaxTorque * (device.series and 0.6 or 1), power / max(ringSpeed, 5), full)
        local knee = device.kickPedal - 0.05
        local share = min(effective / knee, 1)
        if sustaining then
          --the first part of the travel stays within what the battery covers, the rest brings in the engine
          local alone = min(electricPower * 0.9 / max(ringSpeed, 5) / max(normal, 1), 1)
          local travel = balance > 0 and 0.42 + 0.28 * balance or 0.42 * (1 + balance)
          if alone < travel then
            share = share < travel and share * alone / travel or alone + (share - travel) / (1 - travel) * (1 - alone)
          end
        end
        drive = normal * share + (device.kick and full - normal or 0) * max((effective - knee) / (1 - knee), 0)
      end
    end
    local lift = 1 - min(pedal / 0.08, 1)
    local travel = ring * direction
    --lift-off slows the car gently through MG2, and the last bit of speed turns into creep
    local coast = device.coastTorque * (sport and 2 or 1)
    if device.brakeMode then
      --B: three times the usual, as far as the battery can take it; a diesel-electric truck holds its trailer with it
      coast = max(coast, min(device.coastTorque * (device.series and 9 or 3), device.maxRegenTorque, device.chargeLimit / max(ringSpeed, 5)))
    end
    drag = -direction * lift * coast * min(max((travel - 8) / 25, 0), 1)
    if device.creepEnabled and travel < 25 then
      drag = drag + direction * lift * device.creepTorque * min(max((25 - travel) / 15, 0), 1)
    end
    drag = drag - direction * device.regenRequest
  end
  --winding up for a launch: only a light preload against the brakes, the engine revs and charges meanwhile
  if device.launchHold then
    drive = min(drive, device.maxRingTorque * 0.12)
  end
  drive, drag = splitAxles(device, drive, drag, direction, effective, speed, moving and ignition, dt)
  device.driveTorque = drive * direction
  device.driveDemand = drive > 0 and max(pedal, 0.02) or 0
  device.dragTorque = drag
  device.torqueSlew = (900 + 1600 * max(pedal, min(device.regenRequest / max(device.maxRegenTorque, 1) * 2, 1))) * device.slewScale

  --what the brakes may hand over to MG2
  local fade = min(max((speed - 1.5) / 2.5, 0), 1)
  device.regenCapacity = (device.mode == "drive" and ignition) and fade * min(device.maxRegenTorque, device.chargeLimit / max(ringSpeed, 5)) or 0

  --flooring it brings the engine in, a short blip does not
  --the AI uses full throttle for everyday driving, so it only counts while it chases or flees
  local driverMode = ai and ai.mode or "disabled"
  local meansIt = driverMode == "disabled" or driverMode == "chase" or driverMode == "flee"
  if moving and meansIt and not electricOnly and pedal >= device.kickPedal then
    device.kickTimer = device.kickTimer + dt
  else
    device.kickTimer = 0
  end
  if device.kickTimer > 0.35 then
    device.kick = true
  elseif pedal < device.kickPedal - 0.2 or not moving or not meansIt then
    device.kick = false
  end
  if device.launchHold or boost > 0 then
    device.kick = true
  end

  local offset = (soc - chargeGoal) / device.chargeBand
  --a regular hybrid starts charging a little below its target, a plug-in has a narrow band and uses all of it
  device.lowCharge = sustaining and offset < (device.plugIn and (device.lowCharge and -0.5 or -1) or device.lowCharge and 0 or -0.4)
  --once the engine runs it brings the charge back to the target, at a stop only a real gap keeps it on
  device.charging = device.engineOn and sustaining and offset < 0 and (speed > 0.5 or device.lowCharge or offset < -0.25)

  --engine power request, stability and traction control cut it together with the motor
  local cut = min(values.throttleFactor or 1, engine.throttleFactor or 1)
  local drivePower = (drive + device.rearDrive) * cut * ringSpeed / 0.93
  --the engine makes what the wheels need and corrects the charge on the side
  local chargeWish = sustaining and -balance * (balance < 0 and 16000 or 10000) * device.chargeScale or 0
  if device.charging then
    --without a minimum the last percent would take forever and the engine would never rest
    chargeWish = max(chargeWish, 7000 * device.chargeScale)
  end
  local load = sustaining and drivePower > electricPower * (device.engineOn and 0.6 or 1)
  device.loadTimer = load and device.loadTimer + dt or 0
  local request = drivePower + chargeWish
  if device.kick or sport then
    request = request + drive * cut * 45 * effective
  end
  if not moving then
    request = chargeWish + pedal * 20000 * device.chargeScale
  end

  device.engineTimer = device.engineTimer + dt
  local needed = device.kick or device.lowCharge or air or sport or load and (device.engineOn or device.loadTimer > 0.3)
  --lifting off does not stop the engine at once, the next pull often follows within seconds
  device.restTimer = (needed or device.charging) and 0 or device.restTimer + dt
  if not engineUsable then
    device.engineOn = false
  elseif device.netEngineOn ~= nil then
    --a copy of another player's vehicle follows its owner
    if device.engineOn ~= device.netEngineOn then
      device.engineOn = device.netEngineOn
      device.engineTimer = 0
    end
  elseif device.engineOn then
    if device.restTimer > (speed < 0.5 and 2 or device.offDelay) and speed < device.maxElectricSpeed * 0.93 and device.engineTimer > (speed < 0.5 and 1.5 or device.minRunTime) then
      device.engineOn = false
      device.engineTimer = 0
    end
  elseif device.mode ~= "neutral" then
    if device.kick or (device.engineTimer > 1 and (needed or speed > device.maxElectricSpeed)) then
      device.engineOn = true
      device.engineTimer = 0
    end
  end

  --MG1 can only spin so fast, which bounds the engine speed from both sides
  local highest = max(device.mg1MaxAV * device.sunCoef + ring * device.ringCoef, 0)
  local lowest = max(ring * device.ringCoef - device.mg1MaxAV * device.sunCoef, 0)

  local throttle = 0
  local target = 0
  if device.engineOn then
    local power = request
    if not moving or speed < 1 and pedal < 0.05 then
      --standing still it only turns over lightly, and charges harder when the battery really needs it
      power = (device.lowCharge or device.charging) and max(power, 5000 * device.chargeScale) or min(max(power, 0), device.idlePower)
    elseif soc < 0.95 and balance < 0.9 then
      power = max(power, 5000 * device.chargeScale)
    end
    --the battery can only take so much of what the wheels do not use
    power = min(max(power, 0), engineMax, max(drivePower, 0) + device.packLimit)

    --engine speed climbs with road speed instead of jumping to the redline
    local ceiling = device.enginePeakRPM * (device.speedLink + (1 - device.speedLink) * min(speed / device.linkSpeed, 1))
    if sport then
      ceiling = device.enginePeakRPM * min(device.speedLink + 0.15 + (0.85 - device.speedLink) * min(speed / (device.linkSpeed * 0.8), 1), 1)
    end
    if device.kick then
      --flooring it: the engine flares towards its peak power speed almost at once, as in a real power-split hybrid
      ceiling = device.enginePeakRPM * min(0.8 + 0.2 * speed / (device.linkSpeed * 0.4), 1)
    end
    if not sport and not device.kick then
      --everyday driving stays below the limit; long climbs that drain the battery lift it step by step
      local empty = sustaining and min(max((-1 - (filling and (soc - device.chargeTarget) / device.chargeBand or offset)) / 0.75, 0), 1) or 0
      ceiling = min(ceiling, device.quietRPM + (device.enginePeakRPM - device.quietRPM) * empty)
      power = min(power, max(device.quietPower, engineMax * empty))
    end
    device.enginePowerRequest = power
    local wantedRPM = operatingRPM(device, power)
    if device.kick and power >= engineMax * 0.95 then
      --full power is made at the peak power speed exactly, not at the first speed that comes close
      wantedRPM = device.enginePeakRPM
    end
    target = max(min(wantedRPM, ceiling), device.engineMinRPM * (sport and 1.35 or 1)) * rpmToAV

    local running = engine.outputAV1 > device.fireAV
    engine.ignitionCoef = running and 1 or 0
    engine.starterThrottleKillCoef = 1
    if running then
      local rpm = engine.outputAV1 * avToRPM
      local available = max(device.engineTorque[floor(rpm / 50)] or 0, 10)
      local wanted = min(power / max(engine.outputAV1, device.fireAV), device.maxCarrierTorque * 0.95)
      if device.mode == "neutral" then
        throttle = pedal * 0.2
      else
        local losses = (engine.friction or 0) + (engine.dynamicFriction or 0) * engine.outputAV1
        local base = (wanted + losses) / (available + losses)
        device.throttleTrim = min(max(device.throttleTrim + (wanted - (engine.combustionTorque or 0)) / available * 2 * dt, -0.6), 0.6)
        throttle = min(max(base + device.throttleTrim, 0), 1)
      end
    else
      device.throttleTrim = 0
    end
  else
    device.enginePowerRequest = 0
    device.throttleTrim = 0
    engine.ignitionCoef = 0
  end

  target = min(max(target, lowest), highest)
  if device.engineOn then
    if target > device.targetAV then
      --starting is quick, after that the speed rises calmly
      local rate = device.targetAV < device.engineMinRPM * rpmToAV and 500 or device.revRate * (0.35 + 0.65 * effective) * ((sport or device.kick) and 1.4 or 1)
      device.targetAV = min(device.targetAV + rate * dt, target)
    else
      device.targetAV = max(device.targetAV - device.revRate * 0.8 * dt, target)
    end
  else
    device.targetAV = max(device.targetAV - 350 * dt, target)
  end
  device.targetAV = min(max(device.targetAV, lowest), highest)

  values[device.engineThrottleName] = throttle
  device.engineThrottle = throttle
  device.isElectric = ignition and not device.engineOn

  values.ecvtCharge = soc
  values.ecvtElectric = device.isElectric and 1 or 0
  values.ecvtBatteryPower = device.batteryPower * 0.001
  values.ecvtEnginePower = (engine.combustionTorque or 0) * engine.outputAV1 * 0.001
  values.ecvtMotorPower = device.mg2Torque * ring * 0.001 + (device.rear and device.rear.torque * device.rear.outputAV1 * 0.001 or 0)

  lights.update(device.lights, dt, ignition, device.batteryPower * 0.001, device.batteryPowerMax * 0.001, soc, device.mg1AV * avToRPM)

  device.streamTimer = device.streamTimer + dt
  if device.streamTimer > 0.06 and streams.willSend("ecvtData") then
    device.streamTimer = 0
    gui.send(
      "ecvtData",
      {
        mode = device.mode,
        sport = sport,
        driveMode = device.plugIn and device.driveMode or nil,
        brakeMode = device.brakeMode,
        batteryLow = device.plugIn and device.depleted or false,
        ready = ignition,
        engineOn = device.engineOn,
        engineFiring = device.engineOn and engine.outputAV1 > device.fireAV,
        engineRPM = engine.outputAV1 * avToRPM,
        engineMaxRPM = engine.maxRPM,
        mg1RPM = device.mg1AV * avToRPM,
        ringRPM = ring * avToRPM,
        sunRingRatio = device.ringCoef > 0 and device.sunCoef / device.ringCoef or 0,
        series = device.series,
        gridPower = device.gridPower * 0.001,
        --kW, engine mechanical, motors electrical (positive uses power), battery positive while discharging
        enginePower = max((engine.combustionTorque or 0) * engine.outputAV1 * 0.001, 0),
        mg1Power = -device.mg1Electric * 0.001,
        mg2Power = device.mg2Electric * 0.001,
        rearPower = device.rear and device.rear.electricPower * 0.001 or nil,
        rearWheelPower = device.rear and device.rear.outputTorque1 * device.rear.outputAV1 * 0.001 or nil,
        rearTemp = device.rear and device.rear.motor and device.rear.motor.temperature or nil,
        batteryPower = (device.batteryDraw or device.batteryPower) * 0.001,
        wheelPower = device.outputTorque1 * ring * 0.001,
        losses = (device.losses or 0) * 0.001,
        accessories = ((device.accessories or 0) + (device.pack and device.pack.thermalPower or 0)) * 0.001,
        mg1Temp = device.mg1 and device.mg1.temperature,
        mg2Temp = device.mg2 and device.mg2.temperature,
        batteryTemp = device.pack and device.pack.temperature,
        conditioning = device.pack and device.pack.conditioning,
        conditionPower = device.pack and device.pack.thermalPower * 0.001,
        ambient = device.ambient,
        limited = device.limited,
        batteryPowerMax = device.batteryPowerMax * 0.001,
        enginePowerMax = device.enginePeakPower * 0.001,
        charge = soc,
        recovered = device.recoveredEnergy / 3600,
        electricShare = device.tripDistance > 1 and device.electricDistance / device.tripDistance or 0,
        distance = device.tripDistance,
        speed = speed
      }
    )
  end

  --shown as the current ratio in the debug tools
  device.gearRatio = ringSpeed > 1 and engine.outputAV1 / ringSpeed or 1
end

local function setMode(device, mode)
  if mode == "park" and device.mode ~= "park" then
    device.parkEngaged = 0
    device.parkClutchAngle = 0
  end
  device.mode = mode
  if mode ~= "drive" then
    device.regenRequest = 0
  end
end

local function setLock(device, enabled)
  device.lockCoef = enabled and 0 or 1
end

local function registerStorage(device, storageName)
  local storage = energyStorage.getStorage(storageName)
  if storage and storage.type == "electricBattery" then
    device.battery = storage
  end
end

local function applyDeformGroupDamage(device, damageAmount)
  device.damageFrictionCoef = device.damageFrictionCoef + linearScale(damageAmount, 0, 0.01, 0, 0.1)
end

local function setPartCondition(device, subSystem, odometer, integrity, visual)
  device.wearFrictionCoef = linearScale(odometer, 30000000, 1000000000, 1, 2)
  local state = integrity
  if type(integrity) == "number" then
    state = {damageFrictionCoef = linearScale(integrity, 1, 0, 1, 50)}
  end
  device.damageFrictionCoef = state.damageFrictionCoef or 1
end

local function getPartCondition(device)
  return linearScale(device.damageFrictionCoef, 1, 50, 1, 0), {damageFrictionCoef = device.damageFrictionCoef}
end

local function validate(device)
  if not device.parent.deviceCategories.engine then
    log("E", "ecvtGearbox.validate", "The e-CVT has to be connected directly to the engine.")
    return false
  end
  --stands in for the missing converter or flywheel, has to be known before the engine sums it up
  device.additionalEngineInertia = device.jbeamData.additionalEngineInertia or (device.parent.inertia or 0.1) * 0.8 + 0.06
  return true
end

local function calculateInertia(device)
  local outputInertia = 0.1
  local cumulativeGearRatio = 1
  local maxCumulativeGearRatio = 1
  if device.children and #device.children > 0 then
    local child = device.children[1]
    outputInertia = child.cumulativeInertia
    cumulativeGearRatio = child.cumulativeGearRatio
    maxCumulativeGearRatio = child.maxCumulativeGearRatio
  end
  device.cumulativeInertia = outputInertia
  device.invCumulativeInertia = 1 / outputInertia
  device.parkLockSpring = device.parkLockSpringBase or (powertrain.stabilityCoef * powertrain.stabilityCoef * outputInertia * 0.5)
  device.parkLockDamp = device.parkLockDampRatio * sqrt(device.parkLockSpring * outputInertia)
  device.maxParkClutchAngle = device.parkLockTorque / device.parkLockSpring
  device.cumulativeGearRatio = cumulativeGearRatio
  device.maxCumulativeGearRatio = maxCumulativeGearRatio
  device.finalRatio = cumulativeGearRatio
  local rear = powertrain.getDevice("rearMotor")
  device.rear = rear and rear.type == "ecvtRearMotor" and rear or nil
  device.compressors = {}
  for _, other in pairs(device.parent.children or {}) do
    if other.deviceCategories.pneumaticPowerSource then
      table.insert(device.compressors, other)
    end
  end
  if not device.operatingLine then
    buildOperatingLine(device)
    device.targetAV = device.engineMinRPM * rpmToAV
  end
end

--Motor whine: MG2 follows the wheels, MG1 the sun gear. Both use the stock electric motor samples.
local function motorSound(device, data)
  local sound = {id = powertrain.getEngineSoundID(), rpm = newTemporalSmoothingNonLinear(15, 25), load = newTemporalSmoothingNonLinear(20, 20)}
  local node = device.parent.engineNodeID or device.transmissionNodeID or 0
  local sample = "art/sound/blends/" .. (data.sampleName or "ElectricMotor_02") .. ".sfxBlend2D.json"
  local id = obj:getId()
  obj:queueGameEngineLua(string.format("core_sounds.initEngineSound(%d,%d,%q,%s,%f,%f)", id, sound.id, sample, serialize({node}), data.offLoadGain or 1, data.onLoadGain or 1))
  local params = {
    main_gain = data.mainGain or -9,
    eq_a_freq = sounds.hzToFMODHz(data.lowCutFreq or 20),
    eq_b_freq = sounds.hzToFMODHz(data.highCutFreq or 10000),
    eq_c_freq = sounds.hzToFMODHz(data.eqLowFreq or 500),
    eq_c_gain = data.eqLowGain or 0,
    eq_c_reso = data.eqLowWidth or 0,
    eq_d_freq = sounds.hzToFMODHz(data.eqHighFreq or 2000),
    eq_d_gain = data.eqHighGain or 0,
    eq_d_reso = data.eqHighWidth or 0,
    eq_e_gain = 0,
    eq_e_reso = 1,
    onLoadGain = data.onLoadGain or 1,
    offLoadGain = data.offLoadGain or 1,
    muffled = 0.5
  }
  obj:queueGameEngineLua(string.format("core_sounds.setEngineSoundParameterList(%d,%d,%s)", id, sound.id, serialize(params)))
  return sound
end

local function playMotor(sound, speed, load, dt)
  local rpm = sound.rpm:get(abs(speed) * avToRPM, dt)
  obj:setEngineSound(sound.id, rpm, min(sound.load:get(load, dt), 1), sounds.hzToFMODHz(rpm * 0.05), rpm > 5 and 1 or 0)
end

local function updateSounds(device, dt)
  --MG2 runs through its own reduction gear, so it spins faster than the ring
  playMotor(device.mg2Sound, device.outputAV1 * device.mg2Reduction, abs(device.mg2Torque) / max(device.mg2MaxTorque, 1), dt)
  playMotor(device.mg1Sound, device.mg1AV, abs(device.torqueDiff) / max(device.maxCarrierTorque, 1), dt)
end

local function initSounds(device)
  if sounds.usesOldCustomSounds then
    return
  end
  local data = device.jbeamData
  device.mg2Sound = motorSound(device, {sampleName = data.motorSample, mainGain = data.mg2Gain or -9})
  device.mg1Sound = motorSound(device, {sampleName = data.motorSample, mainGain = data.mg1Gain or -15})
  device.updateSounds = updateSounds
end

local function resetSounds(device)
  if device.mg2Sound then
    for _, sound in pairs({device.mg1Sound, device.mg2Sound}) do
      sound.rpm:reset()
      sound.load:reset()
    end
  end
end

local function resetState(device)
  device.outputAV1 = 0
  device.inputAV = 0
  device.outputTorque1 = 0
  device.torqueDiff = 0
  device.isBroken = false
  device.lockCoef = 1
  device.parkClutchAngle = 0
  device.parkEngaged = 0
  device.damageFrictionCoef = 1
  device.wearFrictionCoef = 1

  device.ringTorque = 0
  device.driveDemand = 0
  device.driveTorque = 0
  device.dragTorque = 0
  device.torqueSlew = 1000
  device.regenRequest = 0
  device.regenCapacity = 0
  device.mg2Torque = 0
  device.mg1AV = 0
  device.batteryPower = 0
  device.spentEnergy = 0
  device.dischargeLimit = 0
  device.chargeLimit = 0
  device.packLimit = 0
  device.gridPower = 0
  device.gridMax = device.gridMax or 0
  device.soc = 0

  --the car spawns ready to drive with the engine off
  device.engineOn = false
  device.kick = false
  device.depleted = false
  device.kickTimer = 0
  device.loadTimer = 0
  device.engineTimer = 0
  device.streamTimer = 0
  device.lowCharge = false
  device.heldCharge = nil
  device.rearShare = 0.4
  device.rearDrive = 0
  device.charging = false
  device.restTimer = 0
  device.targetAV = (device.engineMinRPM or 1000) * rpmToAV
  device.throttleTrim = 0
  device.engineThrottle = 0
  device.enginePowerRequest = 0
  device.recoveredEnergy = 0
  device.tripDistance = 0
  device.electricDistance = 0
  device.mg1Electric = 0
  device.mg2Electric = 0
  device.mg1Heat = 0
  device.mg2Heat = 0
  device.mg1Derate = 1
  device.mg2Derate = 1
  device.accessories = 0
  device.ambientTimer = 1
  device.ready = false
  device.isElectric = false
  device.sportMode = false
  device.creepEnabled = false
  electrics.values[device.engineThrottleName] = 0
end

local function reset(device, jbeamData)
  device.gearRatio = 1
  device.cumulativeInertia = 1
  device.cumulativeGearRatio = 1
  device.maxCumulativeGearRatio = 1
  --tuning can change the engine, so the operating line is rebuilt
  device.operatingLine = nil
  resetState(device)
end

local function new(jbeamData)
  local rho = jbeamData.sunRingRatio or 0.379
  local device = {
    deviceCategories = shallowcopy(M.deviceCategories),
    requiredExternalInertiaOutputs = shallowcopy(M.requiredExternalInertiaOutputs),
    outputPorts = shallowcopy(M.outputPorts),
    jbeamData = jbeamData,
    name = jbeamData.name,
    type = jbeamData.type,
    inputName = jbeamData.inputName,
    inputIndex = jbeamData.inputIndex,
    gearRatio = 1,
    cumulativeInertia = 1,
    cumulativeGearRatio = 1,
    maxCumulativeGearRatio = 1,
    isPhysicallyDisconnected = true,
    friction = jbeamData.friction or 0,
    dynamicFriction = jbeamData.dynamicFriction or 0,
    additionalEngineInertia = 0,
    compressors = {},
    lights = {},
    gearCount = 1,
    minGearIndex = 1,
    maxGearIndex = 1,
    gearIndex = 1,
    mode = "park",
    energyStorage = jbeamData.energyStorage,
    engineThrottleName = jbeamData.engineThrottleName or "ecvtEngineThrottle",
    --gear set
    --diesel-electric: the engine turns a generator only, nothing of it reaches the wheels through gears
    series = jbeamData.series == true,
    ringCoef = jbeamData.series == true and 0 or 1 / (1 + rho),
    sunCoef = rho / (1 + rho),
    --motors
    mg1MaxAV = (jbeamData.mg1MaxRPM or 17000) * rpmToAV,
    motorEfficiency = jbeamData.motorEfficiency or 0.94,
    --battery
    --plug-in: electric until the battery is low. Regular: engine and motor share the work all the time
    plugIn = jbeamData.plugIn ~= false,
    --share of charge at which the engine starts to help, and its everyday speed limit
    chargeFloor = min(max((jbeamData.engineStartCharge or 20) / 100, 0.1), 0.85),
    --middle and half width of the charge range that is held while the engine shares the work
    chargeTarget = min(max((jbeamData.chargeTarget or 60) / 100, 0.1), 0.85),
    chargeBand = (jbeamData.chargeBand or 20) / 100,
    --auto, ev, hold or charge; the tuning menu picks between the first two for the spawn
    driveMode = (jbeamData.pureElectric or 0) > 0.5 and "ev" or "auto",
    brakeMode = false,
    quietFactor = (jbeamData.quietEngineSpeed or 100) / 100,
    kickPedal = jbeamData.kickdownPedal or 0.92,
    --engine management
    minRunTime = jbeamData.engineMinRunTime or 3,
    offDelay = jbeamData.engineOffDelay or 4,
    maxElectricSpeed = (jbeamData.maxElectricSpeed or 135) / 3.6,
    speedLink = jbeamData.speedLink or 0.55,
    --park pawl
    parkLockSpringBase = jbeamData.parkLockSpring,
    parkLockTorque = jbeamData.parkLockTorque or 1000,
    parkLockDampRatio = jbeamData.parkLockDampRatio or 0.4,
    velocityUpdate = updateVelocity,
    torqueUpdate = updateTorque,
    updateGFX = updateGFX,
    reset = reset,
    setMode = setMode,
    setLock = setLock,
    validate = validate,
    calculateInertia = calculateInertia,
    registerStorage = registerStorage,
    initSounds = initSounds,
    resetSounds = resetSounds,
    updateSounds = nop,
    mg2Reduction = jbeamData.mg2Reduction or 2.64,
    applyDeformGroupDamage = applyDeformGroupDamage,
    setPartCondition = setPartCondition,
    getPartCondition = getPartCondition
  }

  if type(jbeamData.gearboxNode_nodes) == "table" then
    device.transmissionNodeID = jbeamData.gearboxNode_nodes[1]
  end
  device.breakTriggerBeam = jbeamData.breakTriggerBeam
  if device.breakTriggerBeam == "" then
    device.breakTriggerBeam = nil
  end

  resetState(device)
  return device
end

M.new = new

return M
