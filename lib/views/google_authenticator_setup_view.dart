import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import '../config/app_config.dart';
import '../models/usuario.dart';
import '../services/app_settings.dart';
import '../services/notification_service.dart';
import '../services/totp_helper.dart';
import '../theme/app_theme.dart';
import '../widgets/auth_widgets.dart';

/// Pantalla completa para generar el código QR (`otpauth://totp/...`),
/// vincular la cuenta con la app **Google Authenticator** y verificar
/// la sincronización mediante un código de 6 dígitos en tiempo real.
class GoogleAuthenticatorSetupView extends StatefulWidget {
  final Usuario usuario;

  /// Si es `true`, al completar la verificación cierra la vista devolviendo `true`.
  final bool retornarAlSincronizar;

  const GoogleAuthenticatorSetupView({
    super.key,
    required this.usuario,
    this.retornarAlSincronizar = false,
  });

  @override
  State<GoogleAuthenticatorSetupView> createState() =>
      _GoogleAuthenticatorSetupViewState();
}

class _GoogleAuthenticatorSetupViewState
    extends State<GoogleAuthenticatorSetupView> {
  final _codigoCtrl = TextEditingController();
  Timer? _timer;

  String _secret = '';
  bool _sincronizado = false;
  bool _cargando = true;
  bool _verificando = false;
  int _segundosRestantes = TotpHelper.secondsRemaining();
  String? _error;

  @override
  void initState() {
    super.initState();
    _cargarEstado();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() => _segundosRestantes = TotpHelper.secondsRemaining());
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _codigoCtrl.dispose();
    super.dispose();
  }

  Future<void> _cargarEstado() async {
    final secret = await TotpHelper.obtenerSecreto(widget.usuario.email);
    final sync = await TotpHelper.estaSincronizado(widget.usuario.email);
    if (!mounted) return;
    setState(() {
      _secret = secret;
      _sincronizado = sync;
      _cargando = false;
    });
  }

  String get _otpAuthUri => TotpHelper.getOtpAuthUri(
        widget.usuario.email,
        _secret,
        issuer: AppConfig.appName,
      );

  Future<void> _abrirEnGoogleAuthenticator() async {
    final uri = Uri.parse(_otpAuthUri);
    try {
      final lanzado = await launchUrl(
        uri,
        mode: LaunchMode.externalApplication,
      );
      if (!lanzado && mounted) {
        mostrarMensaje(
          context,
          'No se detectó Google Authenticator en este dispositivo. Escanea el QR o copia la clave manual.',
          error: true,
        );
      }
    } catch (_) {
      if (!mounted) return;
      mostrarMensaje(
        context,
        'Escanea el código QR desde Google Authenticator o ingresa la clave manualmente.',
        error: true,
      );
    }
  }

  void _copiarClave() {
    Clipboard.setData(ClipboardData(text: _secret));
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: const Text('📋 Clave secreta copiada al portapapeles.'),
          backgroundColor: AppTheme.darkPink,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          duration: const Duration(seconds: 2),
        ),
      );
  }

  Future<void> _verificarYSincronizar() async {
    final codigo = _codigoCtrl.text.trim();
    if (codigo.length != 6) {
      setState(() => _error = 'Ingresa los 6 dígitos que muestra Google Authenticator.');
      return;
    }

    setState(() {
      _verificando = true;
      _error = null;
    });

    await Future.delayed(const Duration(milliseconds: 250));
    final valido = TotpHelper.verifyCode(_secret, codigo);

    if (!mounted) return;

    if (!valido) {
      setState(() {
        _verificando = false;
        _error =
            'El código no coincide o acaba de expirar. Verifica el código actual en Google Authenticator y que la hora de tu dispositivo sea automática.';
      });
      return;
    }

    await TotpHelper.marcarSincronizado(widget.usuario.email, true);
    await AppSettings.instance.setCanal2fa('totp');

    if (widget.usuario.id != null) {
      await NotificationService.instance.notificar(
        widget.usuario.id!,
        '🔐 Google Authenticator sincronizado',
        'Tu cuenta ${widget.usuario.email} quedó vinculada con verificación en 2 pasos TOTP.',
        tipo: 'seguridad',
      );
    }

    if (!mounted) return;
    setState(() {
      _verificando = false;
      _sincronizado = true;
      _codigoCtrl.clear();
    });

    mostrarMensaje(
      context,
      '✅ ¡Google Authenticator sincronizado y activado como método 2FA!',
    );

    if (widget.retornarAlSincronizar) {
      Navigator.pop(context, true);
    }
  }

  Future<void> _confirmarRegenerarQr() async {
    final confirmar = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('Generar nueva clave y QR'),
        content: const Text(
          'Si generas una clave nueva, la entrada anterior en tu Google Authenticator dejará de funcionar y deberás volver a escanear este QR.\n\n¿Deseas continuar?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Generar nuevo QR'),
          ),
        ],
      ),
    );
    if (confirmar != true) return;

    final nuevo = await TotpHelper.regenerarSecreto(widget.usuario.email);
    if (!mounted) return;
    setState(() {
      _secret = nuevo;
      _sincronizado = false;
      _error = null;
      _codigoCtrl.clear();
    });
    mostrarMensaje(
      context,
      '🔄 Nuevo QR generado. Escanéalo en Google Authenticator y verifica un código.',
    );
  }

  Future<void> _confirmarDesvincular() async {
    final confirmar = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('Desvincular Google Authenticator'),
        content: const Text(
          'Se desactivará la verificación por Google Authenticator y el canal 2FA regresará a Correo electrónico.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Desvincular'),
          ),
        ],
      ),
    );
    if (confirmar != true) return;

    await TotpHelper.desvincular(widget.usuario.email);
    if (AppSettings.instance.canal2fa == 'totp') {
      await AppSettings.instance.setCanal2fa('email');
    }
    await _cargarEstado();
    if (!mounted) return;
    mostrarMensaje(context, 'Google Authenticator desvinculado.');
  }

  @override
  Widget build(BuildContext context) {
    final oscuro = AppTheme.esOscuro;
    final textoPrincipal = oscuro ? Colors.white : AppTheme.textDark;
    final textoSecundario = oscuro ? Colors.white70 : AppTheme.textMuted;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Google Authenticator'),
      ),
      body: _cargando
          ? Center(child: CircularProgressIndicator(color: AppTheme.darkPink))
          : SafeArea(
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  // ── Banner de estado de sincronización ─────────────────────
                  _bannerEstado(),
                  const SizedBox(height: 16),

                  // ── Paso 1: Código QR y sincronización directa ─────────────
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(18),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _encabezadoPaso(
                            numero: '1',
                            titulo: 'Escanea el código QR',
                            subtitulo:
                                'Abre la app Google Authenticator, toca "+" → "Escanear un código QR".',
                            textoPrincipal: textoPrincipal,
                            textoSecundario: textoSecundario,
                          ),
                          const SizedBox(height: 18),

                          // Contenedor siempre blanco para lectura óptima del QR
                          Center(
                            child: Container(
                              padding: const EdgeInsets.all(16),
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(22),
                                border: Border.all(
                                  color: AppTheme.cardBorderPink,
                                  width: 2,
                                ),
                                boxShadow: [
                                  BoxShadow(
                                    color: AppTheme.darkPink.withValues(alpha: 0.14),
                                    blurRadius: 16,
                                    offset: const Offset(0, 6),
                                  ),
                                ],
                              ),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  QrImageView(
                                    data: _otpAuthUri,
                                    version: QrVersions.auto,
                                    size: 210,
                                    gapless: false,
                                    errorCorrectionLevel: QrErrorCorrectLevel.M,
                                    backgroundColor: Colors.white,
                                    eyeStyle: const QrEyeStyle(
                                      eyeShape: QrEyeShape.square,
                                      color: Color(0xFF1A1A1A),
                                    ),
                                    dataModuleStyle: const QrDataModuleStyle(
                                      dataModuleShape: QrDataModuleShape.square,
                                      color: Color(0xFF1A1A1A),
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  Text(
                                    AppConfig.appName,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 13,
                                      color: Color(0xFF222222),
                                    ),
                                  ),
                                  Text(
                                    widget.usuario.email,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 11.5,
                                      color: Color(0xFF666666),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(height: 16),

                          // Botón para abrir en Google Authenticator en el mismo celular
                          SizedBox(
                            height: 48,
                            child: ElevatedButton.icon(
                              onPressed: _abrirEnGoogleAuthenticator,
                              icon: const Icon(Icons.open_in_new_rounded, size: 19),
                              label: const Text(
                                'Abrir en Google Authenticator',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                          const SizedBox(height: 14),

                          // Clave manual Base32
                          Text(
                            '¿No puedes escanear el QR? Ingresa esta clave manualmente:',
                            style: TextStyle(fontSize: 12, color: textoSecundario),
                          ),
                          const SizedBox(height: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 10,
                            ),
                            decoration: BoxDecoration(
                              color: oscuro
                                  ? const Color(0xFF2A2A2A)
                                  : AppTheme.softPinkBg,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(color: AppTheme.cardBorderPink),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: SelectableText(
                                    TotpHelper.formatearSecreto(_secret),
                                    style: TextStyle(
                                      fontFamily: 'monospace',
                                      fontWeight: FontWeight.bold,
                                      fontSize: 15,
                                      letterSpacing: 1.4,
                                      color: textoPrincipal,
                                    ),
                                  ),
                                ),
                                IconButton(
                                  tooltip: 'Copiar clave secreta',
                                  onPressed: _copiarClave,
                                  icon: Icon(
                                    Icons.copy_rounded,
                                    color: AppTheme.darkPink,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'Cuenta: ${widget.usuario.email} · Tipo: Basada en tiempo (30 s · SHA-1 · 6 dígitos)',
                            style: TextStyle(fontSize: 11, color: textoSecundario),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),

                  // ── Paso 2: Verificar código de Google Authenticator ───────
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(18),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _encabezadoPaso(
                            numero: '2',
                            titulo: _sincronizado
                                ? 'Prueba tu sincronización'
                                : 'Confirma la sincronización',
                            subtitulo:
                                'Escribe el código de 6 dígitos que aparece ahora en tu app Google Authenticator.',
                            textoPrincipal: textoPrincipal,
                            textoSecundario: textoSecundario,
                          ),
                          const SizedBox(height: 14),

                          // Barra de ciclo de 30 segundos
                          Row(
                            children: [
                              Icon(
                                Icons.timer_outlined,
                                size: 16,
                                color: _segundosRestantes <= 6
                                    ? Colors.red
                                    : AppTheme.darkPink,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  'Nuevo código en $_segundosRestantes s',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: _segundosRestantes <= 6
                                        ? Colors.red
                                        : textoSecundario,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: LinearProgressIndicator(
                              value: _segundosRestantes / 30.0,
                              minHeight: 6,
                              backgroundColor: AppTheme.cardBorderPink,
                              valueColor: AlwaysStoppedAnimation<Color>(
                                _segundosRestantes <= 6
                                    ? Colors.red
                                    : AppTheme.darkPink,
                              ),
                            ),
                          ),
                          const SizedBox(height: 14),

                          CodigoField(
                            controller: _codigoCtrl,
                            enabled: !_verificando,
                            onCompleto: (_) => _verificarYSincronizar(),
                          ),

                          if (_error != null) ...[
                            const SizedBox(height: 10),
                            Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: Colors.red.withValues(alpha: 0.1),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: Colors.red.withValues(alpha: 0.35),
                                ),
                              ),
                              child: Row(
                                children: [
                                  const Icon(Icons.error_outline, color: Colors.red, size: 18),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      _error!,
                                      style: const TextStyle(color: Colors.red, fontSize: 12.5),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],

                          const SizedBox(height: 14),
                          SizedBox(
                            height: 48,
                            child: ElevatedButton.icon(
                              onPressed: _verificando ? null : _verificarYSincronizar,
                              icon: _verificando
                                  ? const SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: Colors.white,
                                      ),
                                    )
                                  : const Icon(Icons.verified_user_rounded),
                              label: Text(
                                _sincronizado
                                    ? 'Probar código de Google Authenticator'
                                    : 'Verificar y sincronizar',
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),

                  // ── Acciones de administración de clave ────────────────────
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: AppTheme.darkPink,
                            side: BorderSide(color: AppTheme.darkPink),
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          onPressed: _confirmarRegenerarQr,
                          icon: const Icon(Icons.refresh_rounded, size: 18),
                          label: const Text(
                            'Generar nuevo QR',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                      if (_sincronizado) ...[
                        const SizedBox(width: 10),
                        Expanded(
                          child: OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.red,
                              side: const BorderSide(color: Colors.red),
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                            onPressed: _confirmarDesvincular,
                            icon: const Icon(Icons.link_off_rounded, size: 18),
                            label: const Text(
                              'Desvincular',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 24),
                ],
              ),
            ),
    );
  }

  Widget _bannerEstado() {
    final colorFondo = _sincronizado
        ? const Color(0xFFE8F5E9)
        : const Color(0xFFFFF8E1);
    final colorBorde = _sincronizado
        ? const Color(0xFFA5D6A7)
        : const Color(0xFFFFE082);
    final colorTexto = _sincronizado
        ? const Color(0xFF1B5E20)
        : const Color(0xFF8D6E00);

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colorFondo,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colorBorde),
      ),
      child: Row(
        children: [
          Icon(
            _sincronizado
                ? Icons.check_circle_rounded
                : Icons.qr_code_scanner_rounded,
            color: colorTexto,
            size: 28,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _sincronizado
                      ? 'Sincronizado con Google Authenticator'
                      : 'Pendiente de sincronización',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                    color: colorTexto,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  _sincronizado
                      ? 'Tu app ya genera códigos válidos para iniciar sesión en ${AppConfig.appName}.'
                      : 'Escanea el QR con tu app de Google Authenticator y confirma un código de 6 dígitos.',
                  style: TextStyle(fontSize: 12, color: colorTexto),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _encabezadoPaso({
    required String numero,
    required String titulo,
    required String subtitulo,
    required Color textoPrincipal,
    required Color textoSecundario,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        CircleAvatar(
          radius: 14,
          backgroundColor: AppTheme.darkPink,
          child: Text(
            numero,
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.bold,
              fontSize: 13,
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                titulo,
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 15.5,
                  color: textoPrincipal,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitulo,
                style: TextStyle(fontSize: 12.5, color: textoSecundario),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
