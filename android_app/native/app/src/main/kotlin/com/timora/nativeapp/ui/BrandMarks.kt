package com.timora.nativeapp.ui

import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.timora.nativeapp.R
import com.timora.nativeapp.data.AuthProvider

/**
 * Круглый знак сервиса входа — как `BrandCircle` в iOS. Логотипы — официальные векторы (res/drawable/brand_*):
 * знак ВКонтакте на фирменном #0077FF, круг Telegram, «G» Google, «Я» Яндекса. Круги ВКонтакте, Telegram и
 * Яндекса одинаковы в обеих темах; у Google в тёмной теме подложка #131314 с серой обводкой — по брендбуку.
 */
@Composable
fun BrandCircle(provider: AuthProvider, modifier: Modifier = Modifier, size: Dp = 54.dp) {
    val dark = TimoraColors.dark
    Box(modifier.size(size).clip(CircleShape), contentAlignment = Alignment.Center) {
        when (provider) {
            AuthProvider.VK -> {
                Box(Modifier.size(size).background(Color(0xFF0077FF)))
                Icon(painterResource(R.drawable.brand_vk_mark), null, Modifier.size(size * 0.56f), tint = Color.White)
            }
            AuthProvider.TELEGRAM -> Image(painterResource(R.drawable.brand_telegram), null, Modifier.size(size))
            AuthProvider.YANDEX -> Image(painterResource(R.drawable.brand_yandex), null, Modifier.size(size))
            AuthProvider.GOOGLE -> {
                Box(Modifier.size(size).background(if (dark) Color(0xFF131314) else Color.White, CircleShape)
                    .border(1.dp, if (dark) Color(0xFF8E918F) else Color(0xFFDADCE0), CircleShape))
                Image(painterResource(R.drawable.brand_google), null, Modifier.size(size * 0.42f))
            }
            AuthProvider.EIOS -> Image(painterResource(R.drawable.brand_eios_moodle), null, Modifier.size(size))
            AuthProvider.EMAIL -> Box(Modifier.size(size).background(TimoraColors.surfaceMuted))
        }
    }
}
