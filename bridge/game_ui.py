"""File mailbox for UE4SS. UI snapshots are data only, never executable Lua."""
import os, time, struct, zlib, secrets, math
from pathlib import Path
import ron_dg_bridge as bridge
import controls as api
from telemetry import build_view
from qr_gen import make_matrix


def atomic(path, data):
    tmp = path.with_suffix(path.suffix + '.part')
    tmp.write_bytes(data)
    try:
        os.replace(tmp, path)
    except PermissionError:
        # Windows may keep the destination open while Lua reads it.
        time.sleep(.002)
        os.replace(tmp, path)


def png(rows):
    def block(kind, content):
        return struct.pack('>I', len(content)) + kind + content + struct.pack('>I', zlib.crc32(kind+content))
    head = struct.pack('>IIBBBBB', len(rows[0])//3, len(rows), 8, 2, 0, 0, 0)
    data = zlib.compress(b''.join(b'\0'+row for row in rows), 3)
    return b'\x89PNG\r\n\x1a\n'+block(b'IHDR',head)+block(b'IDAT',data)+block(b'IEND',b'')


def qr_image(text):
    m = make_matrix(text)
    blank = bytes([255]) * ((len(m)+8)*12)
    rows = [blank]*16
    for line in m:
        row = blank[:48] + b''.join(bytes([0 if v else 255])*12 for v in line) + blank[:48]
        rows.extend([row]*4)
    return png(rows + [blank]*16)


def graph(hist, dark=False):
    rows = [bytearray(bytes.fromhex('171820' if dark else 'f5f3ef')*840) for _ in range(300)]
    for y in range(0,300,74): rows[y][:] = bytes.fromhex('343745' if dark else 'dddcd9')*840
    top = max([100]+[v for p in hist['pts'] for v in p[1:] if v is not None])
    for col, color in [(3,'10a984'),(2,'2995ee'),(1,'6954ff')]:
        prev = None
        for p in hist['pts']:
            if p[col] is None:
                prev = None
                continue
            x = int(835*p[0]/max(1,hist['span'])); y = int(295*(1-max(0,p[col])/top))
            a,b = prev or (x,y); n = max(1,abs(x-a),abs(y-b))
            for i in range(n+1):
                xx = 3*round(a+(x-a)*i/n); yy = round(b+(y-b)*i/n)
                for j in range(yy,yy+4): rows[j][xx:xx+12] = bytes.fromhex(color)*4
            prev = x,y
    return png(rows),top


class GameUI:
    def __init__(self, folder, status, stop, log):
        self.root = Path(folder); self.status = status; self.stop = stop; self.log = log
        self.token = secrets.token_hex(8); self.ack = '0'; self.note = ''
        self.qr = ''; self.chart = 0; self.wave_time = 0; self.waves = []; self.flash = 0; self.damage = 0
        self.last_error = 0; self.last_state = {}; self.chart_info = {}; self.view = ''
        self.close()

    def path(self, suffix):
        return self.root/('RON-DG_ui.'+suffix)

    def close(self):
        for ext in ('tsv','cmd','stop','qr.png','chart.png'):
            try: self.path(ext).unlink()
            except OSError: pass

    def apply(self, action, key, value):
        def respond(code, obj):
            if code != 200: raise ValueError(obj.get('error','操作失败'))
        def api_call(route, data):
            api.dispatch(route, data, respond)
        if action == 'page':
            self.view = key
            return
        if action in ('regen','stats/reset','quit'):
            return api_call(action,{})
        if action == 'stop':
            if value not in ('0','1'): raise ValueError('Invalid output command')
            return api_call('estop',{'estop':value=='1'})
        if action == 'manual':
            if float(value)<=0:
                self.status['manual']={'value':0,'until':0}
                return
            return api_call('manual',{'value':float(value),'hold':0.35})
        if action == 'wave':
            units = []
            for pair in value.split(';'):
                level,freq = map(int,pair.split(','));units.append(dict(pattern_intensity=level,frequency=freq))
            old = bridge.load_wave(key) or {}
            api_call('import',{'wave':dict(name=key,units=units,ticks=old.get('ticks',-1)),'apply':True})
            self.wave_time = 0
            return
        if action == 'event':
            kind, field = key.split('.')
            if field == 'enabled': value = value=='1'
            api_call('config', {'events':{kind:{field:value}}})
        elif action == 'key':
            api_call('config',{'hotkeys':{key:value}})
        elif action == 'set':
            if key in ('hud_visible','ui_motion','friendly_fire'): value = value=='1'
            elif key in ('hud_dx','hud_dy','hud_scale','hud_opacity','max_intensity','hit_pulse','gain_per_hp','decay_per_sec'):
                value = float(value)
                if not math.isfinite(value): raise ValueError('数值无效')
            elif key not in ('hud_anchor','channel','wave_name','ui_lang','ui_theme','ws_url'): raise ValueError('未知设置')
            api_call('config',{key:value})
            if key=='ui_theme': self.chart=0
        else: raise ValueError('未知操作')

    def _report(self, exc, now):
        if now-self.last_error>5:
            self.log('UMG: '+repr(exc))
            self.last_error=now

    def poll(self, state, now):
        try:
            stop = self.path('stop')
            if stop.exists() and stop.read_text().strip()==str(os.getpid()): self.stop.set();return
        except OSError as exc:
            self._report(exc, now)
        try:
            cmd = self.path('cmd')
            if cmd.exists():
                data = cmd.read_bytes()
                # A locked mailbox must not delay stop. The ack prevents replay.
                try:
                    cmd.unlink(missing_ok=True)
                except PermissionError as exc:
                    self._report(exc, now)
                if len(data)<8192:
                    token,seq,stamp,action,key,value = data.decode().rstrip('\r\n').split('\t',5)
                    if token==self.token and self.ack!=seq and abs(now-int(stamp))<3:
                        self.ack=seq
                        try:
                            self.apply(action,key,value)
                            self.note='' if action in ('page','manual') else 'updated'
                        except Exception as exc: self.note=str(exc)[:38]
        except (OSError, ValueError) as exc:
            self._report(exc, now)
        try:
            if state: self.last_state=state
            self.snapshot(self.last_state,now)
        except Exception as exc:
            self._report(exc, now)

    def snapshot(self, state, now):
        cfg=bridge.load_config();st=api.snapshot_status()
        fresh=0 <= now-float(state.get('ts') or 0) <= cfg['watchdog_sec']
        if fresh and state.get('damage',0)>0 and state!=getattr(self,'last_hit',None):
            self.flash=now+.7;self.damage=state['damage'];self.last_hit=state
        v=build_view(state,fresh,True,st,cfg,self.flash,self.damage,now)
        out={k:v[k] for k in ('percent_text','fraction','right_top','out_text','status_text','wave_text','rx_text','hp_text','hint_text','ok','estop','hit')}
        note=self.note
        if note=='updated': note='Saved' if cfg['ui_lang']=='en' else '已保存'
        elif note=='Pair first' and cfg['ui_lang']!='en': note='请先扫码配对'
        elif note=='Output off':
            key=cfg['hotkeys']['resume']
            note=f'Output off: press {key} or Resume' if cfg['ui_lang']=='en' else f'输出已关闭：按 {key} 或点「恢复输出」'
        elif note and cfg['ui_lang']=='en' and not note.isascii(): note='Check your input or key binding'
        out.update(token=self.token,stamp=int(now),ack=self.ack,note=note,paired=st.get('paired',False),ui_theme=cfg['ui_theme'])
        for k in ('hud_visible','hud_anchor','hud_dx','hud_dy','hud_scale','hud_opacity','wave_name','max_intensity','gain_per_hp','hit_pulse','decay_per_sec','channel','ui_motion','ui_lang'):
            out[k]=cfg[k]
        out['friendly_fire']=cfg.get('friendly_fire') is True
        for k,val in cfg['hotkeys'].items():out['key_'+k]=val
        for k,ev in cfg['events'].items():
            for field,val in ev.items():out[k+'_'+field]=val
        if now-self.wave_time>2:
            self.waves=bridge.list_waves();self.wave_time=now
        out['count']=len(self.waves)
        for i,w in enumerate(self.waves,1):
            out['wave'+str(i)]=w['name']
            if w['name']==cfg['wave_name']:out['units']=';'.join('%d,%d'%(u['pattern_intensity'],u['frequency']) for u in w['units'])
        stats=st.get('stats') or {}
        for k in ('hits','total_damage','friendly_damage','peak'):out[k]=round(stats.get(k,0),1)
        out['total']=sum(stats.get('events',{}).values())
        for k in bridge.ENERGY_KINDS:out['rank_'+k]=round(stats.get('energy',{}).get(k,0),1)
        qr=st.get('qr_text') if not st.get('paired') else ''
        if qr!=self.qr:
            try:
                if qr: atomic(self.path('qr.png'),qr_image(qr))
                else: self.path('qr.png').unlink(missing_ok=True)
            except PermissionError as exc:
                self._report(exc, now)
                qr=''  # Hide stale QR and retry next poll.
            else:
                self.qr=qr;self.qrid=time.time_ns()
        out['qr']=self.qrid if qr else 0
        if self.view=='stats' and now-self.chart>=2:
            hist=bridge.history_snapshot(900);img,top=graph(hist,cfg['ui_theme']=='dark')
            self.chart=now
            try:
                atomic(self.path('chart.png'),img)
            except PermissionError as exc:
                self._report(exc, now)
            else:
                self.chart_info=dict(chart=time.time_ns(),top=round(top),span='%02d:%02d'%divmod(int(hist['span']),60))
        out.update(self.chart_info)
        def encode(v):return str(int(v) if isinstance(v,bool) else v).replace('\t',' ').replace('\r',' ').replace('\n',' ')
        atomic(self.path('tsv'),''.join(k+'\t'+encode(v)+'\n' for k,v in out.items()).encode())
