package mattecarra.accapp.utils

/** Single-quotes v for a POSIX shell; embedded quotes are closed, escaped and reopened. */
fun shQuoteSingle(v: String): String = "'" + v.replace("'", "'\\''") + "'"
