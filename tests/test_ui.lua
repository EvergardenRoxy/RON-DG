-- From the mod root: lua tests/test_ui.lua. No game, files or network required.
local now,paused,ack,snapshot,cmd=0,false,''
local sliders,buttons,logs={},{},{}
local focus,pump,callback=0
local function noop() end
local obj={}
function obj:IsValid() return not self.invalid end
function obj:IsInViewport() return true end
function obj:IsGamePaused() return paused end
function obj:GetViewportSize() return {X=1920,Y=1080} end
function obj:GetViewportScale() return 1 end
function obj:AddChildToCanvas() return self end
function obj:SetValue(v) self.value=v end
function obj:GetValue() return self.value end
function obj:IsPressed() return self.down end
function obj:SetInputMode_UIOnlyEx() focus=focus+1 end
function obj:SetInputMode_GameOnly() focus=-1 end
local function make(kind)
    local o=setmetatable({Font={},Brush={OutlineSettings={}}},{__index=function(_,k)
        if k:match('^Set') then return obj[k] or noop end
        return obj[k]
    end})
    if kind=='Slider' then sliders[#sliders+1]=o end
    if kind=='Button' then buttons[#buttons+1]=o end
    return o
end
obj.AddToViewport=noop;obj.RemoveFromParent=noop
local pc=make('pc');pc.bShowMouseCursor=false
local env=setmetatable({
    print=function(s) logs[#logs+1]=s end,
    os={clock=function() return now end,time=function() return 100 end,getenv=os.getenv,rename=function() return true end},
    io={open=function(_,mode)
        if mode=='wb' then return {write=function(_,s) cmd=s end,close=noop} end
        return {read=function() return snapshot or 'token\tt\nstamp\t100\nui_lang\ten\nmax_intensity\t50\nqr\t0\nack\t'..ack..'\n' end, close=noop}
    end},
    FName=noop,FText=tostring,require=function() return {GetPlayerController=function() return pc end} end,
    StaticFindObject=function(path) local c=make();c.kind=path:match('%.(%w+)$');return c end,
    StaticConstructObject=function(c) return make(c.kind) end,
    LoopAsync=function(_,fn) pump=fn end,
    ExecuteInGameThread=function(fn) assert(not callback or callback==fn);callback=fn;fn() end,
},{__index=_G})
local ui=assert(loadfile('Scripts/GameUI.lua','t',env))()
local function frame()
    if cmd then ack=cmd:match('^t\t([^\t]+)');cmd=nil end
    now=now+.06;pump();assert(#logs==0,logs[1])
end
ui.start('',noop);ui.toggle();frame()
assert(focus==1 and #sliders==2)
local cap,test=table.unpack(sliders)
test.value=.4;frame()
cap.value=.75;frame()
assert(math.abs(test.value-20/75)<.00001,'level drifted')
snapshot='token\tbad\nstamp\t100\n';test.value=nil;frame();snapshot=nil
assert(focus==1,'partial snapshot or nil caused rebuild')
cap.value=0;frame();assert(test.value==0)
cap.value=.50;frame();assert(test.value==0)
test.value=.4;buttons[#buttons].down=true;frame()
assert(cmd:match('manual\t\t20$'))
cap.value=.15;frame();assert(test.value==1)
paused=true;frame();assert(cmd:match('manual\t\t0$') and pc.bShowMouseCursor)
now=now+.06;ui.toggle();frame();assert(focus==1 and cmd:match('set\tmax_intensity\t15$'))
paused=false;ui.toggle();frame();assert(focus==2)
buttons[#buttons].down=true;frame()
ui.output(true);paused=true;frame();assert(cmd:match('stop\t\t1$'))
print('UI regression OK')
