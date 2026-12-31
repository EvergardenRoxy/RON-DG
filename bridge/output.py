"""Output permission and target selection; no network or file I/O."""
import math


def active_channels(cfg):
    channel = cfg['channel'].upper()
    if channel not in ('A', 'B', 'AB'):
        raise ValueError('Expected channel A, B or AB')
    return list(channel)


def app_percent_value(pct, limit):
    if not limit or not 0 < limit <= 200 or not math.isfinite(pct):
        return 0
    return round(max(0, min(100, pct)) * limit / 100)


def sample_valid(state, now, timeout):
    if not state:
        return False
    hp, ts = state.get('hp'), state.get('ts')
    return (type(hp) in (int, float) and math.isfinite(hp) and hp >= 0
            and type(ts) in (int, float) and 0 <= now - ts <= timeout
            and math.isfinite(state.get('intensity', 0)))


class OutputGate:
    def __init__(self):
        self.enabled = False
        self.armed = False
        self.player = None
        self.alive = False
        self.death_peak = 0.0
        self.death_end = 0.0
        self.death_target = 0.0

    def update(self, cfg, status, state, valid, now):
        """Consume a resume request once. A stop always wins the same tick."""
        resume = status.pop('resume_requested', False)
        stop = status.pop('stop_requested', False)
        player = (state.get('session'), state.get('pawn_epoch')) if state else None
        changed = self.player is not None and player != self.player
        ready = valid and not changed and all(
            0 < (status['limit_' + ch.lower()] or 0) <= 200 for ch in active_channels(cfg))
        if not status['paired'] or stop or cfg['estop'] or (state and state.get('estop')):
            self.enabled = False
        elif resume and ready and state['hp'] > 0:
            self.enabled = True
        # Only an observed live-to-dead transition starts the one-second fade.
        if not self.enabled or not ready or state['hp'] > 0:
            self.death_end = 0.0
        elif self.alive:
            self.death_peak = min(cfg['max_intensity'], status['intensity'] + cfg['hit_pulse'])
            self.death_end = now + 1.0
        self.death_target = self.death_peak * max(0.0, self.death_end - now)
        self.alive = self.enabled and ready and state['hp'] > 0
        self.armed = self.alive or self.death_target > 0
        self.player = player
        status['estop'] = not self.enabled
        if not self.alive:
            status.pop('manual', None)
        return self.armed


def select_target(armed, game, manual, events, maximum, now):
    if not armed:
        return 0.0, False
    testing = bool(manual and now < manual['until'])
    base = manual['value'] if testing else game
    total = base + sum(event['intensity'] for event in events.values())
    return max(0.0, min(maximum, total)), testing
