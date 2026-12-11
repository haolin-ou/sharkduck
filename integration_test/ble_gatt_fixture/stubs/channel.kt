package io.flutter.plugin.common

class MethodChannel {
    data class Event(val method: String, val arguments: Any?)
    val events = mutableListOf<Event>()

    fun invokeMethod(method: String, arguments: Any?) {
        events.add(Event(method, arguments))
    }

    interface Result {
        fun error(errorCode: String, errorMessage: String?, errorDetails: Any?)
        fun success(result: Any?)
        fun notImplemented()
    }
}
