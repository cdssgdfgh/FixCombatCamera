-- Game-thread aggregates. Sample the world delta, never infer FPS from the 50 ms timer.
local helpers=require("UEHelpers")
local P={on=require("FCCConfig").PerformanceLogging,adaptive=true,adaptiveRays=true}
local clock=os and os.clock
local function now() return clock and clock()*1000 or 0 end
local function log(s) print("[FCCPerf] "..s.."\n") end
local function worldDelta()
    local v=helpers.GetGameViewportClient()
    if v and v:IsValid() then
        local ms=helpers.GetGameplayStatics():GetWorldDeltaSeconds(v)*1000
        if ms>0 then return ms end
    end
end
local function bucket()
    return {n=0,total=0,peak=0,slow=0,lookup=0,lookupMax=0,lookups=0,scans=0,scan=0,
        cached=0,fallback=0,held=0,light=0,reused=0,reverse=0,recovered=0,deferred=0,
        scanMax=0,queries=0,complex=0,sweeps=0,qmax=0,gap=0,gaps=0,frames=0,delta=0,
        deltaMax=0,over33=0,over50=0}
end
local b=bucket()
local state,previous,start,lookup,scan
-- Exclusive times in ms. Retain only numbers, never scene objects.
local names={"base","rays","wide","complex","details","predict","objects","geometry","reverse","near","tail"}
local stage,since,totals,slow,frame,hist,weights=nil,0,{},{},{},{},{}
local cost,peakCost,drops,lastKB=0,0,0,nil
local function memory()
    if not collectgarbage then return end
    local ok,kb=pcall(collectgarbage,"count")
    if ok and type(kb)=="number" then return kb end
end
function P.stage(label)
    if not stage then return end
    local t=now()
    frame[stage]=(frame[stage] or 0)+t-since
    stage,since=label,t
end
local events={}
function P.count(key)
    if stage then events[key]=(events[key] or 0)+1 end
end
local function detail()
    local function quantile(q)
        local n=0
        for i=0,100 do
            n=n+(hist[i] or 0)
            if n>=b.n*q then return i end
        end
    end
    local out={("p50=%d p95=%d p99=%d selfMs=%.2f selfPeak=%.2f heapDrops=%d heapKB=%.0f"):format(
        quantile(.50),quantile(.95),quantile(.99),cost,peakCost,drops,lastKB or -1)}
    for _,k in ipairs(names) do
        out[#out+1]=("%s=%.2f/%0.2f"):format(k,totals[k] or 0,slow[k] or 0)
    end
    for _,k in ipairs({"marked","parts","bounds","candidates","hide","restore","command","projection","slowReverse","slowParts","slowCommand","boundsHit","partsHit","ownerHit","clear","medium","full","rapid","escalate","survey","forecast","wall","wallHold","depthCap","sideGeo","centerGeo","geoRead","geoHit","geoMissing","geoBudget","geoMiss","geoInstance","geoFallback","geoError","skipForecast","staticReuse","emptyLayer","layerSaved","forecastLimited","stackReuse","focusSaved","detailLimited","deepClip","sideCap","ownerReuse","detailSaved","complexSaved"}) do
        out[#out+1]=k.."N="..(weights[k] or 0)
    end
    print(("[FCCStages] %s n=%d "):format(state,b.n)..table.concat(out," ").."\n")
    totals,slow,hist,weights={},{},{},{}
    cost,peakCost,drops=0,0,0
end
local function flush()
    if b.n==0 then return end
    if b.worst then
        print(("[FCCSpike] %s over5=%d n=%d worst=%s\n"):format(state,b.over5,b.n,b.worst))
    end
    local function mean(s,n) return n>0 and s/n or 0 end
    detail()
    log(("%s n=%d monitorMs=%.3f peakMs=%.3f ge4ms=%d lookupN=%d lookupMs=%.3f lookupMax=%.3f scans=%d scanMs=%.3f scanMax=%.3f traces=%d traceMax=%d complex=%d sweeps=%d gapMaxMs=%.1f gapGe100=%d deltaN=%d worldMs=%.2f worldMax=%.2f ge33=%d ge50=%d"):format(
        state,b.n,b.total/b.n,b.peak,b.slow,b.lookups,mean(b.lookup,b.lookups),b.lookupMax,
        b.scans,mean(b.scan,b.scans),b.scanMax,b.queries,b.qmax,b.complex,b.sweeps,b.gap,b.gaps,
        b.frames,mean(b.delta,b.frames),b.deltaMax,b.over33,b.over50)
        ..(" cached=%d fallback=%d held=%d light=%d reused=%d reverse=%d recovered=%d deferred=%d"):format(
            b.cached,b.fallback,b.held,b.light,b.reused,b.reverse,b.recovered,b.deferred))
    b=bucket()
end
function P.boundary()
    flush()
    previous=nil
end
function P.begin()
    P.path,P.held=nil,false
    P.light,P.reused=false,0
    P.reverse,P.recovered,P.deferred=0,0,0
    lookup,scan=nil,nil
    P.traces,P.complex,P.sweeps=0,0,0
    start=now()
    stage,since="base",start
    P.parts,P.command=false,false
end
function P.overBudget() return P.on and stage~=nil and now()-start>=2 end
function P.time() return now() end
function P.controller(t) lookup=now()-t end
function P.scanned(t) scan=now()-t end
function P.finish(mode)
    local stop=now()
    local elapsed=stop-start
    frame[stage]=(frame[stage] or 0)+stop-since
    stage=nil
    if state~=mode then P.boundary() state=mode end
    -- One worst sample per interval, plus the number over budget.
    if elapsed>5 then
        b.over5=(b.over5 or 0)+1
        if elapsed>b.peak then
            local top,ms="base",0
            local list={}
            for _,k in ipairs(names) do
                local v=frame[k] or 0
                if v>ms then top,ms=k,v end
                if v>0 then list[#list+1]=("%s:%.2f"):format(k,v) end
            end
            b.worst=("%.2f index=%d top=%s traces=%d complex=%d sweeps=%d reverse=%d marked=%d candidates=%d command=%d stages=%s"):format(
                elapsed,b.n+1,top,P.traces,P.complex,P.sweeps,P.reverse,events.marked or 0,
                events.candidates or 0,events.command or 0,table.concat(list,","))
        end
    end
    for k,v in pairs(events) do weights[k]=(weights[k] or 0)+v events[k]=nil end
    for k,v in pairs(frame) do
        totals[k]=(totals[k] or 0)+v
        if elapsed>=4 then slow[k]=(slow[k] or 0)+v end
        frame[k]=nil
    end
    if elapsed>=4 then
        if P.reverse>0 then weights.slowReverse=(weights.slowReverse or 0)+1 end
        if P.parts then weights.slowParts=(weights.slowParts or 0)+1 end
        if P.command then weights.slowCommand=(weights.slowCommand or 0)+1 end
    end
    local bin=math.max(0,math.min(100,math.floor(elapsed+.5)))
    hist[bin]=(hist[bin] or 0)+1
    local kb=memory()
    if kb and lastKB and kb<lastKB then drops=drops+1 end
    lastKB=kb
    local gap=previous and start-previous or 0
    previous=start
    b.n=b.n+1
    b.total,b.peak=b.total+elapsed,math.max(b.peak,elapsed)
    if elapsed>=4 then b.slow=b.slow+1 end
    if lookup then
        if P.path=="cached" then b.cached=b.cached+1 end
        if P.path=="fallback" then b.fallback=b.fallback+1 end
        b.lookups=b.lookups+1
        b.lookup,b.lookupMax=b.lookup+lookup,math.max(b.lookupMax,lookup)
    end
    if P.light then b.light=b.light+1 end
    b.reused=b.reused+(P.reused or 0)
    b.reverse,b.recovered=b.reverse+(P.reverse or 0),b.recovered+(P.recovered or 0)
    b.deferred=b.deferred+(P.deferred or 0)
    if P.held then
        b.held=b.held+1
    elseif scan then
        b.scans=b.scans+1
        b.scan,b.scanMax=b.scan+scan,math.max(b.scanMax,scan)
    end
    b.queries,b.qmax=b.queries+P.traces,math.max(b.qmax,P.traces)
    b.complex,b.sweeps=b.complex+P.complex,b.sweeps+P.sweeps
    b.gap=math.max(b.gap,gap)
    if gap>=100 then b.gaps=b.gaps+1 end
    local ok,ms=pcall(worldDelta)
    if ok and ms then
        b.frames=b.frames+1
        b.delta,b.deltaMax=b.delta+ms,math.max(b.deltaMax,ms)
        if ms>=33 then b.over33=b.over33+1 end
        if ms>=50 then b.over50=b.over50+1 end
    end
    local overhead=now()-stop
    cost,peakCost=cost+overhead,math.max(peakCost,overhead)
    if b.n>=60 then flush() end
end
if P.on then log("0.7.4 Trace Reuse Diagnostic | timer="..(clock and "os.clock" or "unavailable").." | sampled world delta in ms") end
return P
