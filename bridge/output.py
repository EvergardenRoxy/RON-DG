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
    return (type(hp) in (int, float) and math.isfinite(hp) and hp > 0
            and type(ts) in (int, float) and 0 <= now - ts <= timeout
            and math.isfinite(state.get('intensity', 0)))


class OutputGate:
    def __init__(self):
        self.armed = False
        self.player = None

    def update(self, cfg, status, state, valid):
        """Consume a resume request once. A stop always wins the same tick."""
        resume = status.pop('resume_requested', False)
        stop = status.pop('stop_requested', False)
        player = (state.get('session'), state.get('pawn_epoch')) if state else None
        reason = ''
        if not status['paired']:
            reason = 'Not paired'
        elif not valid:
            reason = 'No live player sample'
        elif self.player is not None and player != self.player:
            reason = 'Player changed'
        elif any(not 0 < (status['limit_' + ch.lower()] or 0) <= 200
                 for ch in active_channels(cfg)):
            reason = 'Waiting for channel limits'
        elif stop or cfg['estop'] or state.get('estop'):
            reason = 'Output off'
        self.player = player
        self.armed = not reason and (self.armed or resume)
        status['estop'] = not self.armed
        status['stop_reason'] = reason or ('' if self.armed else 'Resume required')
        if not self.armed:
            status.pop('manual', None)
        return self.armed


def select_target(armed, game, manual, events, maximum, now):
    if not armed:
        return 0.0, False
    testing = bool(manual and now < manual['until'])
    base = manual['value'] if testing else game
    total = base + sum(event['intensity'] for event in events.values())
    return max(0.0, min(maximum, total)), testing
