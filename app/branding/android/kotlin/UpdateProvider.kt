package com.smv.smv_vpn

import androidx.core.content.FileProvider

/** Отдаёт скачанный APK системному установщику (свой класс — чтобы не
 *  пересекаться с FileProvider из плагинов). */
class UpdateProvider : FileProvider()
