"""Final timed-input enforcement inside the existing V340 Input process."""

import time


class TimedRefusal(Exception):
    pass


def guarded_command(control, request, original, action_refused):
    owner = request.get("owner")
    if not isinstance(owner, str) or len(owner) != 40:
        return control.status(False, "未知 SharkDuck 会话")
    operation = request.get("operation")
    try:
        control.events()
        if request.get("action") == "sharkduck_probe" and request.get("selftest") is True:
            return {**control.status(not control.failure), "helper_version": 1}
        if control.failure or control.real or control.owner not in (None, owner):
            raise TimedRefusal("实体手柄或另一会话正在控制")
        if request.get("action") == "sharkduck_probe":
            return control.status()
        armed_at, deadline = request.get("armed_at"), request.get("deadline")
        if type(armed_at) is not int or type(deadline) is not int:
            raise TimedRefusal("操作许可不可用")
        if armed_at < control.sharkduck_after_ns:
            raise TimedRefusal("输入早于当前设备控制代际")
        epoch = control.event_epoch
        checking = False

        def guard():
            nonlocal checking
            if checking:
                # Kernel takeover cleanup may itself notify a neutral pose.
                return
            checking = True
            try:
                control.events()
                if (time.monotonic_ns() >= deadline or control.event_epoch != epoch
                        or control.failure or control.real or control.owner not in (None, owner)):
                    raise TimedRefusal("操作许可过期或设备控制权已变化")
            finally:
                checking = False

        guard()
        control.robot.sharkduck_guard = guard
        try:
            if operation == "frame":
                frame = request.get("frame")
                axes, buttons = control.frame(frame)
                if (buttons or axes["dx"] or axes["dy"]
                        or request.get("mode") not in ("drive", "head")):
                    raise TimedRefusal("未知的连续输入")
                control.mode = request["mode"]
                return original({
                    "action": "state", "owner": owner, "frame": frame,
                    "context": {"settings": request.get("settings") or {}},
                })
            if operation == "skill":
                skill = request.get("skill")
                if not isinstance(skill, str) or not 2 <= len(skill) <= 64:
                    raise TimedRefusal("动作不可用")
                return original({"action": "skill", "owner": owner, "skill": skill})
            if control.owner is not None:
                raise TimedRefusal("请先结束连续输入")
            methods = {
                "prepare_home": ("robot.init", {}),
                "stand": ("robot.enable", {"on": True, "toggle": False}),
                "relax": ("robot.relax", {}),
            }
            command = methods.get(operation)
            if command is None:
                raise TimedRefusal("操作不可用")
            result = control.robot.request(*command)
            if not isinstance(result, dict) or result.get("accepted") is not True:
                return {**control.status(False, "指令结果未确认"), "outcome": "unknown"}
            return control.status()
        finally:
            control.robot.sharkduck_guard = None
    except (TimedRefusal, action_refused) as error:
        # Cleanup this owner only, even if another client had subsequently taken over.
        if control.owner == owner:
            control.release(takeover=bool(control.real))
        return control.status(False, str(error))
    except (OSError, ValueError, TypeError, KeyError):
        if control.owner == owner:
            control.release(takeover=bool(control.real))
        control.robot.close()
        return {**control.status(False, "提交结果未确认"), "outcome": "unknown"}
