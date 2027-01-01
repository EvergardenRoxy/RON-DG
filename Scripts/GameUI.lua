-- Native RON-DG UI. Only the game-thread pump may access UObjects.
local UI = {}
local base = (os.getenv('TEMP') or os.getenv('TMP') or 'C:\\Windows\\Temp') .. '\\RON-DG_ui.'
local S, queue, inflight, serial, seq = {}, {}, nil, 0, 0
local hud, menu, pc, cursor, page, pending, hidePending, previous, lastRead, lastLookup
local want, offline, rebuild, clock = false, true, false, os.clock
local ink,mut,bg,white,violet,mint,red = '23222C','716F80','F5F3EF','FFFFFF','6956FF','0B9977','D84555'
local preview,cache,classes,images={},{},{},{}
local dark=false
local night={['23222C']='F5F3EF',['716F80']='B8BAC9',F5F3EF='14151B',FFFFFF='22242E',EAE7F9='333444',['6956FF']='B3A4FF',EEECE8='373942',D9D6F1='53566B',B16E10='FFC867',['0B9977']='44DAB2'}
local function n(key,default) return preview[key] or tonumber(S[key]) or default or 0 end
local function tr(zh,en) if S.ui_lang=='en' then return en end return zh end
local waveEN={['呼吸']='Breath',['冲击']='Impact',['经典']='Classic',['渐强']='Crescendo',['脉冲']='Pulse'}
local function waveLabel(v) return tr(v,waveEN[v] or v) end
local function clean(x) return (tostring(x or ''):gsub('[\t\r\n]',' ')) end
local function send(action,key,value)
    if offline then return end
    key=key or ''
    local stopping=action=='stop' and value==1
    for i=#queue,1,-1 do
        local old=queue[i]
        if old[1]==action and old[2]==key then
            if action=='stop' and old[3]=='1' and not stopping then return end
            table.remove(queue,i)
        elseif stopping and old[1]=='manual' then table.remove(queue,i) end
    end
    local cmd={action,key,clean(value),clock()}
    if stopping then
        -- 急停不等普通命令的回执；已有 cmd 文件由 Hub 消费后再投递。
        inflight=nil
        table.insert(queue,1,cmd)
    elseif action=='manual' and value==0 then
        -- Release ahead of settings, but never ahead of an emergency stop.
        table.insert(queue,queue[1] and queue[1][1]=='stop' and 2 or 1,cmd)
    else
        queue[#queue+1]=cmd
    end
end
local function read()
    local f=io.open(base..'tsv','rb')
    if f then
        local data,err=f:read('*a')
        f:close()
        if err then print('[RON-DG] UI snapshot: '..err) end
        local nextState={}
        for line in (data or ''):gmatch('([^\n]*)\n') do
            local k,v=line:match('^([%w_]+)\t(.*)$')
            if not k then nextState=nil;break end
            nextState[k]=v
        end
        if data and data:sub(-1)=='\n' and nextState and nextState.token and tonumber(nextState.stamp) and nextState.ui_lang and nextState.qr then
            if nextState.token~=S.token then queue={}; inflight=nil;rebuild=true;preview={} end
            for k,v in pairs(preview) do if tonumber(nextState[k])==v then preview[k]=nil end end
            S=nextState
        end
    end
    offline=math.abs(os.time()-n('stamp'))>2
    if offline then queue={};inflight=nil;hidePending=nil;return end
    if inflight then
        if S.ack==inflight.id then inflight=nil
        elseif clock()-inflight.at>2 then inflight=nil;queue={} end
    end
end
local function dispatch()
    if offline or inflight or #queue==0 then return end
    local cmd=table.remove(queue,1)
    if not cmd or clock()-cmd[4]>(cmd[1]=='manual' and .24 or 2) then return end
    local id=tostring(os.time())..'_'..tostring(seq);seq=seq+1
    local file=io.open(base..'part','wb')
    if not file then return end
    file:write(table.concat({S.token,id,os.time(),cmd[1],cmd[2],cmd[3]},'\t'));file:close()
    if os.rename(base..'part',base..'cmd') then inflight={id=id,at=clock()} else table.insert(queue,1,cmd) end
end
local function alive(o) return o and o:IsValid() end
local function lib(path)
    if not alive(classes[path]) then classes[path]=StaticFindObject('/Script/'..path) end
    return classes[path]
end
local function make(kind,outer)
    serial=serial+1
    return StaticConstructObject(lib('UMG.'..kind),outer,FName('Rdg_'..kind..'_'..serial))
end
local function color(hex,a)
    local function ch(i) local v=tonumber(hex:sub(i,i+1),16)/255;return v<.04045 and v/12.92 or ((v+.055)/1.055)^2.4 end
    return {R=ch(1),G=ch(3),B=ch(5),A=a or 1}
end
local function panel(scale,x,y,interactive)
    local w=make('UserWidget',pc);local tree=make('WidgetTree',w);w.WidgetTree=tree
    local root=make('CanvasPanel',tree);tree.RootWidget=root
    w:SetVisibility(interactive and 4 or 3);root:SetVisibility(interactive and 4 or 3)
    return {w=w,tree=tree,root=root,s=scale,x=x,y=y,updates={},buttons={},inputs={}}
end
local function place(p,kind,x,y,w,h,interactive)
    local o=make(kind,p.tree);local slot=p.root:AddChildToCanvas(o)
    slot:SetAutoSize(false);slot:SetPosition({X=p.x+x*p.s,Y=p.y+y*p.s});slot:SetSize({X=w*p.s,Y=h*p.s})
    o:SetVisibility(interactive and 0 or 3);return o,slot
end
local function bind(p,fn) p.updates[#p.updates+1]=fn;fn() end
local function dynamic(p,value,apply)
    if type(value)~='function' then apply(value);return end
    local last=nil
    bind(p,function() local v=value();if v~=last then apply(v);last=v end end)
end
local function rect(p,x,y,w,h,c,r)
    local o,slot=place(p,'Image',x,y,w,h)
    if r then pcall(function()
        local b=o.Brush;local a=r*p.s;b.DrawAs=4;b.OutlineSettings.RoundingType=0
        b.OutlineSettings.Width=0;b.OutlineSettings.CornerRadii={X=a,Y=a,Z=a,W=a};o:SetBrush(b)
    end) end
    local themed=dark and p.buttons and p.themed
    dynamic(p,c,function(v) o:SetColorAndOpacity(color(themed and (v==violet and '6854DF' or night[v]) or v)) end);return o,slot
end
local function text(p,x,y,w,h,v,size,c,align)
    local o=place(p,'TextBlock',x,y,w,h)
    local font=o.Font;font.Size=math.max(7,math.floor(size*p.s+.5));o:SetFont(font)
    o:SetJustification(align or 0)
    dynamic(p,c or ink,function(k) o:SetColorAndOpacity({SpecifiedColor=color(p.themed and k~=white and night[k] or k),ColorUseRule=0}) end)
    dynamic(p,v,function(k) o:SetText(FText(tostring(k or ''))) end);return o
end
local function texture(p,x,y,w,h,path,version)
    local o=place(p,'Image',x,y,w,h);o:SetVisibility(1)
    dynamic(p,version,function(k)
        o:SetVisibility(1);if not k or k=='0' then return end
        local hit=images[path]
        if hit and hit.id==k and alive(hit.obj) then o:SetBrushFromTexture(hit.obj,false);o:SetVisibility(3);return end
        local ok,t=pcall(function() return lib('Engine.Default__KismetRenderingLibrary'):ImportFileAsTexture2D(pc,path) end)
        if ok and alive(t) then images[path]={id=k,obj=t};o:SetBrushFromTexture(t,false);o:SetVisibility(3) end
    end)
end
local function field(k) return function() return S[k] or '--' end end
local function positionHud(p,vw,vh)
    local sc=math.min(n('hud_scale',1),vw/360,vh/208);local a=S.hud_anchor or 'tr'
    local x=({l=20,c=(vw-340*sc)/2,r=vw-340*sc-20})[a:sub(2)]
    local y=({t=20,m=(vh-188*sc)/2,b=vh-188*sc-20})[a:sub(1,1)]
    x=math.max(0,math.min(vw-340*sc,x+n('hud_dx')))
    y=math.max(0,math.min(vh-188*sc,y+n('hud_dy')))
    if menu and not menu.positioning then
        local gap=menu.x-14
        sc=math.min(sc,gap/340)
        x=a:sub(2)=='l' and 8 or vw-340*sc-8
        y=math.min(vh-188*sc,y)
    end
    local opacity=n('hud_opacity',.92)
    if p.zoom~=sc then p.w:SetRenderScale({X=sc,Y=sc});p.zoom=sc end
    if p.left~=x or p.top~=y then p.w:SetRenderTranslation({X=x,Y=y});p.left=x;p.top=y end
    if p.alpha~=opacity then p.w:SetRenderOpacity(opacity);p.alpha=opacity end
end
local function drawHud(vw,vh)
    local sc=1
    local p=panel(sc,0,0,false)
    p.w:SetRenderTransformPivot({X=0,Y=0})
    local function accent() return S.estop=='1' and 'FF6479' or S.hit=='1' and 'FFD166' or '8B6CFF' end
    rect(p,0,0,340,188,function() return S.hit=='1' and accent() or '303340' end,20)
    rect(p,1,1,338,186,'13141A',19);texture(p,16,13,21,21,UI.logo,'1')
    text(p,45,13,155,24,tr('RON-DG · 实时强度','RON-DG · LIVE'),11,'F5F3EF')
    rect(p,211,10,113,26,'252833',13)
    text(p,212,14,111,23,field('status_text'),10,function() return S.ok=='1' and '44E4B7' or 'FFD166' end,1)
    text(p,15,38,185,55,field('percent_text'),28,'F5F3EF');text(p,190,43,133,24,field('right_top'),11,accent,2)
    text(p,191,67,132,22,field('out_text'),10,'A7ABB8',2);rect(p,16,94,308,7,'252833',4)
    local fill,slot=rect(p,16,94,1,7,accent,4)
    dynamic(p,function() return n('fraction') end,function(v) slot:SetSize({X=math.max(1,v*308)*sc,Y=7*sc});fill:SetVisibility(v>0 and 3 or 1) end)
    text(p,16,108,168,21,field('hp_text'),10,'A7ABB8');text(p,182,108,142,21,field('wave_text'),10,'A7ABB8',2)
    text(p,16,130,310,22,field('rx_text'),10,'C6C4D3');rect(p,9,153,322,27,'1D1F28',12)
    text(p,18,158,181,21,function() return (S.key_open_menu or 'F5')..tr('  游戏内控制台','  Console') end,10,'B9A8FF')
    text(p,198,158,124,21,field('hint_text'),10,'C6C4D3',2);positionHud(p,vw,vh);p.w:AddToViewport(85);return p
end
local function button(p,x,y,w,label,fn,style,h,hold)
    h=h or 40
    local o=place(p,'Button',x,y,w,h,true);o:SetRenderOpacity(0);pcall(function() o.IsFocusable=false end)
    local entry={o=o,fn=fn,hold=hold};table.insert(p.buttons,entry)
    rect(p,x,y,w,h,function() return entry.down and '5142CA' or (type(style)=='function' and style() or style) or 'EAE7F9' end,12)
    text(p,x+2,y+(h-22)/2,w-4,27,label,12,function() return (entry.down or style) and white or violet end,1)
end
local function limit() return n('max_intensity') end
local function slider(p,x,y,w,label,get,min,max,step,commit,suffix,localChange)
    local control=place(p,'Slider',x,y+23,w,32,true)
    control:SetSliderBarColor(color(dark and night.D9D6F1 or 'D9D6F1'));control:SetSliderHandleColor(color(dark and night[violet] or violet))
    local e={value=get(),o=control,commit=commit};table.insert(p.inputs,e)
    local function resize(hi)
        -- Keep the absolute level, not the old thumb position.
        e.hi=hi
        local span=math.max(step,hi-min)
        control:SetStepSize(step/span)
        control:SetValue((math.min(e.value,hi)-min)/span)
        if type(max)=='function' then control:SetIsEnabled(hi>min) end
    end
    local dynamicMax=type(max)=='function'
    resize(dynamicMax and max() or max)
    e.value=math.min(e.value,e.hi)
    text(p,x,y,w-65,24,label,11,mut);text(p,x+w-86,y,86,24,function() return string.format('%.4g',e.value)..(suffix or '') end,11,violet,2)
    e.poll=function()
        if dynamicMax then
            local hi=max()
            if hi~=e.hi then resize(hi) end
        end
        local gv=control:GetValue()
        if type(gv)~='number' then return end
        local v=math.floor(gv*(e.hi-min)/step+.5)*step+min
        v=math.max(min,math.min(v,e.hi))
        if math.abs(e.value-v)>step*.1 then
            e.value=v;e.due=clock()+.10;p.dirty=true
            if localChange then localChange(v) end
        end
        if e.due and clock()>=e.due then e.due=nil;commit(e.value) end
    end
end
local function setting(p,x,y,w,label,k,lo,hi,step,suffix)
    slider(p,x,y,w,label,function() return n(k) end,lo,hi,step,function(v) send('set',k,v) end,suffix,function(v) preview[k]=v end)
end
local function cycle(current,dir)
    local count=n('count');if count<1 then return end
    for i=1,count do if S['wave'..i]==current then return S['wave'..((i-1+dir)%count+1)] end end
    return S.wave1
end
local function switchPage(id) if menu and page==id then return end;page=id;rebuild=true;send('page',page) end
local function toggle(key) send('set',key,S[key]=='1' and 0 or 1) end
local function enabled(key) return function() return S[key]=='1' and mint or '878492' end end
local function onoff(key) return function() return S[key]=='1' and tr('开启','On') or tr('关闭','Off') end end
local pages={}
local function title(p,x,y,w,label) text(p,x,y,w,36,label,16,ink) end
local function input(p,x,y,w,v)
    local o=place(p,'EditableTextBox',x,y,w,40,true);o:SetText(FText(v or ''))
    return function() return o:GetText():ToString() end
end
local function waveNav(p,x,y,w)
    button(p,x,y,48,'<',function() send('set','wave_name',cycle(S.wave_name,-1)) end)
    text(p,x+48,y+7,w-96,30,function() return waveLabel(S.wave_name) end,14,violet,1)
    button(p,x+w-48,y,48,'>',function() send('set','wave_name',cycle(S.wave_name,1)) end)
end
function pages.home(p)
    rect(p,30,149,358,488,white,21);title(p,57,173,300,tr('设备配对','Pair device'))
    text(p,53,210,310,28,tr('使用 DG-LAB App 扫码连接','Scan in the DG-LAB app'),12,mut)
    text(p,61,347,296,50,function() return S.paired=='1' and tr('设备已连接','Paired') or tr('等待中继…','Waiting for relay') end,16,mint,1)
    texture(p,82,248,250,250,base..'qr.png',function() return S.qr or '0' end)
    button(p,56,516,303,tr('刷新二维码','Refresh QR'),function() send('regen') end)
    for i,ch in ipairs({'A','B','AB'}) do button(p,56+(i-1)*104,575,95,ch,function() send('set','channel',ch) end,function() return S.channel==ch and violet or '918DA8' end) end
    rect(p,405,149,565,488,white,21);title(p,435,173,330,tr('实时输出','Live intensity'))
    text(p,435,215,246,68,field('percent_text'),35,violet);text(p,675,225,264,30,field('hp_text'),14,ink,2);text(p,675,259,264,30,field('out_text'),13,mut,2)
    text(p,435,292,504,32,field('rx_text'),13,mut);waveNav(p,435,341,503)
    setting(p,435,408,503,tr('强度上限','Intensity limit'),'max_intensity',0,100,1,'%')
    local test=0
    slider(p,435,499,310,tr('测试大小','Test level'),function() return test end,0,limit,1,function() end,'%',function(v) test=v end)
    button(p,760,503,177,tr('按住测试','Hold to test'),function(down) send('manual','',down and test or 0) end,violet,49,true)
    text(p,435,578,505,34,function()
        if S.paired=='0' then return tr('请先扫码配对','Scan the QR code to pair first') end
        if S.estop=='1' then return tr('输出已关闭：请先点「恢复输出」或按 ','Output off: click Resume or press ')..S.key_resume end
        return tr('松开停止测试，输出受强度上限限制。','Release to stop. The output limit applies.')
    end,11,function() return S.estop=='1' and red or mut end)
end
local kinds={'flash','gas','reload','civilian'}
local function labels() return {flash=tr('闪光弹','Flash'),gas=tr('催泪瓦斯','Gas'),reload=tr('换弹癌','Reload'),civilian=tr('击杀平民','Civilian'),hit=tr('受击','Hit')} end
function pages.events(p)
    local names=labels()
    for i,k in ipairs(kinds) do
        local y=149+(i-1)*99;rect(p,30,y,940,89,white,18);text(p,50,y+29,102,31,names[k],13,ink)
        button(p,149,y+24,75,onoff(k..'_enabled'),function() send('event',k..'.enabled',S[k..'_enabled']=='1' and 0 or 1) end,enabled(k..'_enabled'))
        button(p,242,y+24,150,function() return waveLabel(S[k..'_wave'] or '-')..'  >' end,function() send('event',k..'.wave',cycle(S[k..'_wave'],1)) end)
        slider(p,420,y+17,240,tr('大小','Level'),function() return n(k..'_intensity') end,0,limit,1,function(v) send('event',k..'.intensity',v) end,'%')
        slider(p,694,y+17,247,tr('持续','Duration'),function() return n(k..'_duration') end,.2,math.max(5,n(k..'_duration')),.1,function(v) send('event',k..'.duration',v) end,' s')
    end
    rect(p,30,549,940,88,white,18);slider(p,54,565,343,tr('换弹余弹阈值','Remaining rounds'),function() return n('reload_threshold') end,0,60,1,function(v) send('event','reload.threshold',v) end)
    text(p,427,578,506,36,tr('余弹达到阈值时换弹触发。点击波形名称切换。','Reload at or above threshold. Click a wave to cycle.'),12,mut)
end
function pages.mapping(p)
    rect(p,30,149,940,488,white,21);title(p,60,177,750,tr('强度映射   /   掉血与反馈','Damage and intensity'))
    text(p,558,180,248,30,tr('误伤队友增加强度','Friendly fire feedback'),13,ink,2)
    button(p,823,175,104,onoff('friendly_fire'),function() toggle('friendly_fire') end,enabled('friendly_fire'))
    setting(p,62,244,390,tr('每掉 1 HP 增益','Gain per HP'),'gain_per_hp',0,5,.05,'%')
    setting(p,537,244,390,tr('单次受击脉冲','Hit pulse'),'hit_pulse',0,30,.5,'%')
    setting(p,62,351,390,tr('每秒衰减','Decay per second'),'decay_per_sec',0,50,.5,'%')
    setting(p,537,351,390,tr('强度上限','Intensity limit'),'max_intensity',0,100,1,'%')
    rect(p,62,467,865,133,bg,17);text(p,88,489,795,35,tr('单次受击示例  ·  掉血 20 HP','Single hit example  ·  20 HP lost'),14,mut)
    text(p,88,532,812,51,function() return string.format('20 × %.2f%% + %.1f%%    →    %.1f%%',n('gain_per_hp'),n('hit_pulse'),math.min(n('max_intensity'),20*n('gain_per_hp')+n('hit_pulse'))) end,20,violet)
end
local draft,editing,index,unitSource=nil,nil,1,nil
local function loadDraft()
    draft={};editing=S.wave_name;unitSource=S.units
    for a,b in (S.units or ''):gmatch('(%d+),(%d+)') do draft[#draft+1]={tonumber(a),tonumber(b)} end
    if #draft==0 then draft={{0,100}} end
    index=1
end
function pages.waves(p)
    if not draft or editing~=S.wave_name or unitSource~=S.units then loadDraft() end
    rect(p,30,149,940,488,white,21);waveNav(p,57,169,332)
    text(p,450,179,480,27,tr('柱高 = 强度     绿点 = 频率','Height = intensity     Green dot = frequency'),12,mut,2)
    rect(p,55,227,890,169,bg,16)
    local start=math.floor((index-1)/20)*20+1;local count=math.min(20,#draft-start+1);local step=856/count
    for j=start,start+count-1 do
        local x=72+(j-start)*step;local w=math.min(step-6,62);x=x+(step-w)/2
        local bar,slot=rect(p,x,245,w,131,j==index and violet or 'BFB8FC',5)
        local _,dot=rect(p,x+w/2-5,245,10,10,mint,5)
        dynamic(p,function() return draft[j][1] end,function(a)
            local h=math.max(2,a*1.31);slot:SetPosition({X=p.x+x*p.s,Y=p.y+(376-h)*p.s});slot:SetSize({X=w*p.s,Y=h*p.s}) end)
        dynamic(p,function() return draft[j][2] end,function(b) dot:SetPosition({X=p.x+(x+w/2-5)*p.s,Y=p.y+(370-b*1.24)*p.s}) end)
        local hit=place(p,'Button',x,237,w,148,true);hit:SetRenderOpacity(0);p.buttons[#p.buttons+1]={o=hit,fn=function() index=j;rebuild=true end}
    end
    button(p,57,416,52,'<',function() index=math.max(1,index-1);rebuild=true end)
    text(p,110,425,108,28,index..'  /  '..#draft,13,ink,1)
    button(p,220,416,52,'>',function() index=math.min(#draft,index+1);rebuild=true end)
    button(p,294,416,145,tr('添加段','Add segment'),function() if #draft<100 then table.insert(draft,index+1,{draft[index][1],draft[index][2]});index=index+1;rebuild=true end end)
    button(p,452,416,145,tr('删除段','Remove'),function() if #draft>1 then table.remove(draft,index);index=math.min(index,#draft);rebuild=true end end)
    button(p,797,416,145,tr('放弃修改','Revert'),function() loadDraft();rebuild=true end)
    for j,label in ipairs({tr('波形强度','Intensity'),tr('频率','Frequency')}) do
        slider(p,58+(j-1)*466,476,412,label,function() return draft[index][j] end,0,100,1,function() end,nil,function(v) draft[index][j]=v end)
    end
    local name=input(p,58,563,480,editing)
    button(p,560,563,382,tr('保存并应用  /  改名另存','Save and apply  /  Rename to copy'),function()
        local pairs={};for j,v in ipairs(draft) do pairs[j]=string.format('%d,%d',v[1],v[2]) end
        send('wave',name(),table.concat(pairs,';'))
    end,violet)
end
function pages.stats(p)
    for j,v in ipairs({{'peak',tr('峰值 %','Peak %')},{'hits',tr('受击','Hits')},{'total_damage',tr('自身掉血 HP','HP lost')},{'friendly_damage',tr('误伤 HP','Friendly fire HP')},{'total',tr('事件','Events')}}) do
        local x=30+(j-1)*190;rect(p,x,149,180,86,white,18);text(p,x+16,158,148,26,v[2],12,mut);text(p,x+16,184,148,40,field(v[1]),18,violet)
    end
    rect(p,30,252,491,385,white,21);rect(p,537,252,433,385,white,21)
    title(p,54,277,320,tr('本局趋势','Session history'));text(p,343,280,148,30,field('span'),13,mut,2)
    texture(p,57,344,436,175,base..'chart.png',function() return S.chart or '0' end)
    text(p,57,319,110,24,field('top'),10,mut);text(p,57,531,129,24,tr('输出强度','Intensity'),11,violet);text(p,185,531,120,24,tr('设备回传','Device'),11,'268DE6');text(p,328,531,120,24,tr('血量','HP'),11,mint)
    button(p,57,576,198,tr('重置统计','Reset statistics'),function() if p.confirm and clock()<p.confirm then send('stats/reset');p.confirm=nil else p.confirm=clock()+3 end end)
    text(p,267,585,244,32,function() return p.confirm and clock()<p.confirm and tr('再次点击确认','Click again to confirm') or '' end,11,red)
    title(p,560,277,345,tr('输出排行   /   %·s','Output ranking   /   %·s'))
    local names=labels();local keys={'hit','flash','gas','reload','civilian'}
    bind(p,function() table.sort(keys,function(a,b) if n('rank_'..a)==n('rank_'..b) then return a<b end return n('rank_'..a)>n('rank_'..b) end) end)
    for i=1,5 do
        local y=342+(i-1)*55;text(p,561,y,102,28,function() return names[keys[i]] end,12,ink)
        rect(p,662,y+8,180,9,'EEECE8',5);local bar,slot=rect(p,662,y+8,1,9,i==1 and mint or violet,5)
        dynamic(p,function() return n('rank_'..keys[i])/math.max(.01,n('rank_'..keys[1])) end,function(v) slot:SetSize({X=math.max(1,180*v)*p.s,Y=9*p.s});bar:SetVisibility(v>0 and 3 or 1) end)
        text(p,845,y,102,27,function() return string.format('%.1f',n('rank_'..keys[i])) end,11,ink,2)
    end
end
function pages.options(p)
    rect(p,30,149,456,488,white,20);rect(p,501,149,469,488,white,20)
    title(p,54,171,223,tr('HUD 位置','HUD position'));button(p,350,166,104,onoff('hud_visible'),function() toggle('hud_visible') end,enabled('hud_visible'))
    for i,a in ipairs({'tl','tc','tr','ml','mc','mr','bl','bc','br'}) do
        button(p,58+((i-1)%3)*136,226+math.floor((i-1)/3)*48,124,a:upper(),function() send('set','hud_anchor',a) end,function() return S.hud_anchor==a and violet or 'A29EB0' end)
    end
    setting(p,58,393,187,tr('缩放','Scale'),'hud_scale',.6,2.5,.05)
    setting(p,265,393,187,tr('透明度','Opacity'),'hud_opacity',.3,1,.05)
    setting(p,58,475,187,tr('水平','X offset'),'hud_dx',-1500,1500,5)
    setting(p,265,475,187,tr('垂直','Y offset'),'hud_dy',-1500,1500,5)
    button(p,58,565,188,function() return p.positioning and tr('靠边预览','Dock preview') or tr('原位预览','Actual position') end,function() p.positioning=not p.positioning;p.dirty=true end)
    button(p,265,565,188,tr('重置偏移','Reset offset'),function() preview.hud_dx=nil;preview.hud_dy=nil;send('set','hud_dx',0);send('set','hud_dy',0);p.reset=true end)
    title(p,528,171,392,tr('快捷键','Hotkeys'))
    local acts={'open_menu','toggle_hud','wave_next','wave_prev','estop','resume'}
    local labels= S.ui_lang=='en' and {'Console','HUD','Next wave','Previous','Output off','Resume'} or {'控制台','显示 HUD','下一波形','上一波形','关闭输出','恢复输出'}
    for i,k in ipairs(acts) do
        local y=223+(i-1)*61;text(p,527,y+8,158,30,labels[i],12,ink)
        local val=input(p,688,y,136,S['key_'..k]);button(p,839,y,105,tr('绑定','Bind'),function() send('key',k,val()) end)
    end
    text(p,528,594,412,28,tr('输入键名，如 F5、K、SPACE。','Enter a key name: F5, K, SPACE.'),11,mut)
end
local function drawMenu(vw,vh)
    local sc=math.min(vw/1580,vh/744,1.35);local p=panel(sc,(vw-1000*sc)/2,(vh-700*sc)/2,true)
    p.themed=dark
    rect(p,0,0,1000,700,bg,27);texture(p,30,23,42,42,UI.logo,'1');text(p,85,27,224,44,'RON-DG',20,ink)
    text(p,211,34,144,33,field('status_text'),12,function() return S.ok=='1' and mint or 'B16E10' end,2)
    button(p,608,23,199,function() return S.estop=='1' and tr('恢复输出','Resume') or tr('关闭输出','Output off') end,function() UI.stop(S.estop~='1') end,function() return S.estop=='1' and mint or red end)
    button(p,821,23,149,tr('返回游戏','Close'),function() want=false end)
    local list={'home','events','mapping','waves','stats','options'}
    local names=S.ui_lang=='en' and {'Devices','Events','Mapping','Waves','Statistics','Settings'} or {'设备连接','事件设置','强度映射','波形编辑','本局统计','界面与按键'}
    for i,id in ipairs(list) do button(p,30+(i-1)*158,87,149,names[i],function() switchPage(id) end,page==id and violet or nil) end
    button(p,372,23,113,dark and tr('浅色','Light') or tr('暗色','Dark'),function() send('set','ui_theme',dark and 'light' or 'dark') end)
    button(p,495,23,102,tr('English','中文'),function() send('set','ui_lang',tr('en','zh')) end)
    pages[page](p)
    text(p,34,657,542,29,function() return (S.key_open_menu or 'F5')..tr(' 控制台    ·    ',' Console    ·    ')..(S.key_toggle_hud or 'F6')..' HUD    ·    '..(S.key_estop or 'F9')..tr(' 关闭输出',' Off') end,11,mut)
    text(p,567,657,397,30,function() return (inflight or #queue>0) and tr('正在同步…','Syncing…') or S.note or '' end,11,violet,2)
    p.w:AddToViewport(80);return p
end
local function remove(p)
    if not p then return end
    pcall(function() if alive(p.w) then p.w:RemoveFromParent() end end)
end
local function release()
    if cursor==nil then return end
    local old=cursor;cursor=nil
    pcall(function()
        if not alive(pc) then return end
        pc.bShowMouseCursor=old
        local inputLib=lib('UMG.Default__WidgetBlueprintLibrary')
        if old then inputLib:SetInputMode_GameAndUIEx(pc,nil,0,false,false) else inputLib:SetInputMode_GameOnly(pc,false) end
    end)
end
local function flush(p)
    if not p then return end
    for _,e in ipairs(p.inputs) do if e.due then e.due=nil;e.commit(e.value) end end
    for _,e in ipairs(p.buttons) do if e.hold and e.down then e.fn(false);e.down=false end end
end
local function close(paused)
    if menu then flush(menu);remove(menu);menu=nil;send('page','closed') end
    for _,p in pairs(cache) do remove(p) end
    cache={}
    if paused then cursor=nil else release() end
    want=false
end
local function teardown()
    close();remove(hud);hud=nil;pc=nil;previous=nil;images={};classes={};preview={};lastLookup=nil
end
local function refreshControls(p)
    for i,update in ipairs(p.updates) do
        if update then
            local ok,err=pcall(update)
            if not ok then
                print('[RON-DG] UMG update '..i..': '..tostring(err))
                p.updates[i]=false
            end
        end
    end
end
local function buttons(p,now)
    for _,e in ipairs(p.inputs) do if alive(e.o) then e.poll() end end
    for _,e in ipairs(p.buttons) do
        local down=alive(e.o) and e.o:IsPressed()==true
        if down and not e.down then
            if not e.hold then flush(p) end
            e.fn(true);e.next=now+.12
        elseif e.hold and e.down and (not down or now>=e.next) then e.fn(down);e.next=now+.12 end
        if e.down~=down then p.dirty=true end
        e.down=down
        if rebuild or not want then break end
    end
end
local function tick()
    local now=clock();local refresh=not lastRead or now-lastRead>=(menu and .045 or .10)
    if refresh then read();lastRead=now end
    if offline then
        if pc or menu or hud then teardown() end
        if pending and now>pending then pending=nil end
        return
    end
    if not lastLookup or now-lastLookup>1 or not alive(pc) then
        lastLookup=now
        local obj=require('UEHelpers').GetPlayerController()
        if not alive(obj) then teardown();return end
        if pc and (not alive(pc) or pc:GetAddress()~=obj:GetAddress()) then teardown() end
        pc=obj
    end
    if (menu or pending or want) and lib('Engine.Default__GameplayStatics'):IsGamePaused(pc) then
        -- The game's pause screen owns the cursor and input mode.
        pending=nil
        close(true)
    end
    if pending then pending=nil;want=not want;if want then switchPage('home') end end
    if hidePending then hidePending=nil;toggle('hud_visible') end
    if menu and (not alive(menu.w) or not menu.w:IsInViewport()) then close() end
    if menu and want and not rebuild then buttons(menu,now) end
    if not want and menu then close() end
    if not refresh and not rebuild and not (menu and menu.dirty) then return end
    local layout=lib('UMG.Default__WidgetLayoutLibrary');local size=layout:GetViewportSize(pc);local scale=layout:GetViewportScale(pc)
    if not size or not scale or scale<=0 or size.X<2 or size.Y<2 then teardown();return end
    local vw,vh=size.X/scale,size.Y/scale
    dark=S.ui_theme~='light'
    local sig=table.concat({vw,vh,S.ui_lang,S.ui_theme or 'dark'},':')
    if sig~=previous then
        for _,p in pairs(cache) do remove(p) end
        cache={};remove(hud);hud=nil;previous=sig
    end
    if want then
        local layoutKey=sig..page..(page=='waves' and S.wave_name or '')
        if not menu or rebuild or menu.layoutKey~=layoutKey or (menu.reset and not inflight and #queue==0) then
            flush(menu)
            if menu and menu.id~=page and menu.sig==sig and menu.id~='waves' and not menu.reset then
                menu.w:SetVisibility(1);menu.positioning=false;menu.confirm=nil
                for _,entry in ipairs(menu.buttons) do entry.down=false end
                cache[menu.id]=menu
            else remove(menu) end
            menu=cache[page];cache[page]=nil;rebuild=false
            if menu and alive(menu.w) and menu.w:IsInViewport() and menu.limit==n('max_intensity') then
                menu.w:SetVisibility(4)
            else
                remove(menu);menu=drawMenu(vw,vh);menu.layoutKey=layoutKey;menu.sig=sig;menu.id=page;menu.limit=n('max_intensity')
            end
            if cursor==nil then cursor=pc.bShowMouseCursor==true end
            menu.focus=true
        end
        if menu.focus or not pc.bShowMouseCursor then
            menu.focus=false
            pc.bShowMouseCursor=true
            lib('UMG.Default__WidgetBlueprintLibrary'):SetInputMode_UIOnlyEx(pc,menu.w,0,false)
        end
    end
    if S.hud_visible=='1' or want then
        if not hud or not alive(hud.w) or not hud.w:IsInViewport() then remove(hud);hud=drawHud(vw,vh) end
        positionHud(hud,vw,vh)
        refreshControls(hud)
    elseif hud then remove(hud);hud=nil end
    if menu then refreshControls(menu);menu.dirty=false end
    rebuild=false
end
function UI.toggle() pending=clock()+8 end
function UI.hud() hidePending=true end
function UI.output(off) send('stop','',off and 1 or 0) end
function UI.start(root,stop)
    UI.logo=root..'Scripts\\RON.png';UI.stop=stop
    local queued,retry,nextTick=false,0,0
    local function update()
        tick()
        dispatch()
    end
    local function gameTick()
        local ok,err=pcall(update)
        if not ok then
            print('[RON-DG] UMG: '..tostring(err));pcall(teardown);retry=clock()+3
        end
        nextTick=clock()+(menu and .006 or .10);queued=false
    end
    local function pump()
        if not queued and (pending or hidePending or clock()>=nextTick) and clock()>=retry then
            queued=true
            ExecuteInGameThread(gameTick)
        end
        return false
    end
    LoopAsync(8,pump)
    if type(RegisterLoadMapPreHook)=='function' then pcall(RegisterLoadMapPreHook,function() pcall(teardown) end) end
end
return UI
