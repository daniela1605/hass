import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'security_service.dart';

/// Implementación estándar de TOTP (RFC 6238 / RFC 4226) compatible al 100%
/// con Google Authenticator, Microsoft Authenticator y Authy.
///
/// Incluye persistencia segura (cifrada con AES-GCM) del secreto por usuario
/// y control del estado de sincronización.
class TotpHelper {
  TotpHelper._();

  static const String _base32Chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';
  static const String _prefSecretPrefix = 'totp_secret_v1_';
  static const String _prefSyncPrefix = 'totp_synced_v1_';

  static String _emailKey(String email) => email.trim().toLowerCase();

  /// Genera una clave secreta Base32 determinística de respaldo para el usuario.
  static String secretForUser(String email) {
    final cleanEmail = _emailKey(email);
    final digest =
        sha256.convert(utf8.encode('tiendita_totp_salt_$cleanEmail')).bytes;
    final sb = StringBuffer();
    for (int i = 0; i < 16; i++) {
      sb.write(_base32Chars[digest[i] % 32]);
    }
    return sb.toString();
  }

  /// Genera un secreto Base32 criptográficamente seguro (160 bits = 32 chars Base32),
  /// recomendado por RFC 4226 y Google Authenticator.
  static String generarSecretoAleatorio({int longitud = 32}) {
    final rnd = Random.secure();
    final sb = StringBuffer();
    for (int i = 0; i < longitud; i++) {
      sb.write(_base32Chars[rnd.nextInt(32)]);
    }
    return sb.toString();
  }

  /// Formatea el secreto en bloques de 4 caracteres para lectura o ingreso manual.
  /// Ejemplo: `ABCD EFGH IJKL MNOP`
  static String formatearSecreto(String secret) {
    final limpio = secret.toUpperCase().replaceAll(RegExp(r'\s+'), '');
    final sb = StringBuffer();
    for (int i = 0; i < limpio.length; i++) {
      if (i > 0 && i % 4 == 0) sb.write(' ');
      sb.write(limpio[i]);
    }
    return sb.toString();
  }

  /// Obtiene el secreto TOTP persistido del usuario (descifrado).
  /// Si no existe uno personalizado, genera y guarda el secreto inicial para ese correo.
  static Future<String> obtenerSecreto(String email) async {
    final prefs = await SharedPreferences.getInstance();
    final key = '$_prefSecretPrefix${_emailKey(email)}';
    final guardado = prefs.getString(key);
    if (guardado != null && guardado.isNotEmpty) {
      final descifrado = SecurityService.descifrar(guardado);
      if (descifrado.isNotEmpty) return descifrado;
    }
    // Se conserva compatibilidad con cuentas existentes mediante secretForUser
    final inicial = secretForUser(email);
    await prefs.setString(key, SecurityService.cifrar(inicial));
    return inicial;
  }

  /// Genera y persiste un nuevo secreto aleatorio para el usuario.
  /// Reinicia el estado de sincronización hasta que se verifique el nuevo QR.
  static Future<String> regenerarSecreto(String email) async {
    final prefs = await SharedPreferences.getInstance();
    final nuevo = generarSecretoAleatorio();
    final key = '$_prefSecretPrefix${_emailKey(email)}';
    await prefs.setString(key, SecurityService.cifrar(nuevo));
    await prefs.setBool('$_prefSyncPrefix${_emailKey(email)}', false);
    return nuevo;
  }

  /// Indica si el usuario ya escaneó el QR y validó su primer código en Google Authenticator.
  static Future<bool> estaSincronizado(String email) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool('$_prefSyncPrefix${_emailKey(email)}') ?? false;
  }

  /// Marca la cuenta como sincronizada o no sincronizada con Google Authenticator.
  static Future<void> marcarSincronizado(String email, bool sincronizado) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('$_prefSyncPrefix${_emailKey(email)}', sincronizado);
  }

  /// Desvincula Google Authenticator para el usuario y elimina su secreto personalizado.
  static Future<void> desvincular(String email) async {
    final prefs = await SharedPreferences.getInstance();
    final k = _emailKey(email);
    await prefs.remove('$_prefSecretPrefix$k');
    await prefs.setBool('$_prefSyncPrefix$k', false);
  }

  /// Decodifica una cadena Base32 a bytes.
  static Uint8List _base32Decode(String input) {
    final cleaned = input.toUpperCase().replaceAll('=', '').replaceAll(' ', '');
    int buffer = 0;
    int bitsLeft = 0;
    final bytes = <int>[];

    for (int i = 0; i < cleaned.length; i++) {
      final val = _base32Chars.indexOf(cleaned[i]);
      if (val == -1) continue;
      buffer = (buffer << 5) | val;
      bitsLeft += 5;
      if (bitsLeft >= 8) {
        bitsLeft -= 8;
        bytes.add((buffer >> bitsLeft) & 0xFF);
      }
    }
    return Uint8List.fromList(bytes);
  }

  /// Genera el código TOTP de 6 dígitos actual (o para una fecha específica).
  static String generateCode(String base32Secret, {DateTime? time}) {
    final t = (time ?? DateTime.now()).toUtc().millisecondsSinceEpoch ~/ 1000;
    final counter = t ~/ 30; // ventana estándar de 30 segundos

    // El contador se codifica como un entero de 8 bytes en formato Big-Endian
    final counterBytes = Uint8List(8);
    var temp = counter;
    for (int i = 7; i >= 0; i--) {
      counterBytes[i] = temp & 0xFF;
      temp = temp >> 8;
    }

    final keyBytes = _base32Decode(base32Secret);
    final hmac = Hmac(sha1, keyBytes);
    final hash = hmac.convert(counterBytes).bytes;

    // Truncamiento dinámico según RFC 4226
    final offset = hash[hash.length - 1] & 0x0F;
    final binary = ((hash[offset] & 0x7F) << 24) |
        ((hash[offset + 1] & 0xFF) << 16) |
        ((hash[offset + 2] & 0xFF) << 8) |
        (hash[offset + 3] & 0xFF);

    final otp = binary % 1000000;
    return otp.toString().padLeft(6, '0');
  }

  /// Verifica si el código ingresado coincide con el esperado, permitiendo
  /// una tolerancia de ±30 segundos (ventana anterior, actual y siguiente) para
  /// absorber pequeños desfases de reloj entre el teléfono y la app.
  static bool verifyCode(String base32Secret, String candidate, {DateTime? time}) {
    final cleaned = candidate.trim().replaceAll(RegExp(r'\s+'), '');
    if (cleaned.length != 6 || !RegExp(r'^\d{6}$').hasMatch(cleaned)) {
      return false;
    }

    final now = (time ?? DateTime.now()).toUtc();
    for (int delta = -1; delta <= 1; delta++) {
      final checkTime = now.add(Duration(seconds: delta * 30));
      if (generateCode(base32Secret, time: checkTime) == cleaned) {
        return true;
      }
    }
    return false;
  }

  /// Segundos restantes antes de que cambie el código de 30 segundos (1 a 30).
  static int secondsRemaining({DateTime? time}) {
    final sec = ((time ?? DateTime.now()).toUtc().millisecondsSinceEpoch ~/ 1000) % 30;
    return 30 - sec;
  }

  /// URI estándar `otpauth://` (Google Authenticator Key URI Format) para
  /// generar el código QR o abrir directamente en la app de Google Authenticator.
  static String getOtpAuthUri(
    String email,
    String secret, {
    String issuer = 'Mi Tiendita',
  }) {
    final encIssuer = Uri.encodeComponent(issuer.trim());
    final encEmail = Uri.encodeComponent(email.trim());
    final cleanSecret = secret.trim().toUpperCase().replaceAll(' ', '');
    return 'otpauth://totp/$encIssuer:$encEmail'
        '?secret=$cleanSecret'
        '&issuer=$encIssuer'
        '&algorithm=SHA1'
        '&digits=6'
        '&period=30';
  }
}
