import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import '../config/app_config.dart';
import '../models/usuario.dart';
import '../services/app_settings.dart';
import '../services/auth_service.dart';
import '../services/otp_service.dart';
import '../services/totp_helper.dart';
import '../theme/app_theme.dart';
import '../widgets/auth_widgets.dart';

/// Paso 2 del inicio de sesión: código de verificación (2FA).
/// Soporta Correo, SMS y Google Authenticator (TOTP con código QR).
/// Devuelve `true` con Navigator.pop si el código es correcto.
class OtpView extends StatefulWidget {
  final Usuario usuario;
  const OtpView({super.key, required this.usuario});

  @override
  State<OtpView> createState() => _OtpViewState();
}

class _OtpViewState extends State<OtpView> {
  final _codigoCtrl = TextEditingController();
  late String _canal; // 'email' | 'sms' | 'totp'
  EnvioCodigo? _envio;
  bool _enviando = false;
  bool _verificando = false;
  String? _error;
  Timer? _timer;
  int _segReenvio = 0;
  Duration _restante = Duration.zero;

  String _totpSecret = '';
  bool _totpSincronizado = false;
  bool _mostrarQrEnLinea = false;

  @override
  void initState() {
    super.initState();
    _totpSecret = TotpHelper.secretForUser(widget.usuario.email);
    _cargarTotp();

    final prefCanal = AppSettings.instance.canal2fa;
    if (prefCanal == 'totp') {
      _canal = 'totp';
    } else if (prefCanal == 'sms' && widget.usuario.tieneTelefono) {
      _canal = 'sms';
    } else {
      _canal = 'email';
    }

    if (_canal != 'totp') {
      _enviar();
    }
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
  }

  Future<void> _cargarTotp() async {
    final secret = await TotpHelper.obtenerSecreto(widget.usuario.email);
    final sync = await TotpHelper.estaSincronizado(widget.usuario.email);
    if (!mounted) return;
    setState(() {
      _totpSecret = secret;
      _totpSincronizado = sync;
      _mostrarQrEnLinea = !sync;
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _codigoCtrl.dispose();
    super.dispose();
  }

  String get _otpAuthUri => TotpHelper.getOtpAuthUri(
        widget.usuario.email,
        _totpSecret,
        issuer: AppConfig.appName,
      );

  void _tick() {
    if (!mounted) return;
    setState(() {
      _segReenvio =
          OtpService.instance.segundosParaReenviar('login', '${widget.usuario.id}');
      if (_envio != null) {
        final r = _envio!.vence.difference(DateTime.now());
        _restante = r.isNegative ? Duration.zero : r;
      }
    });
  }

  Future<void> _enviar() async {
    if (_canal == 'totp') return;

    setState(() {
      _enviando = true;
      _error = null;
    });
    final envio = await AuthService.instance.enviarOtpLogin(
      widget.usuario,
      _canal == 'sms' ? CanalOtp.sms : CanalOtp.email,
    );
    if (!mounted) return;
    setState(() {
      _envio = envio;
      _enviando = false;
      _codigoCtrl.clear();
    });
    _tick();
  }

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
          'No se encontró Google Authenticator instalado. Escanea el QR o copia la clave manual.',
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

  Future<void> _verificar() async {
    final codigo = _codigoCtrl.text.trim();
    if (codigo.length != 6) {
      setState(() => _error = 'Ingresa los 6 dígitos.');
      return;
    }
    setState(() {
      _verificando = true;
      _error = null;
    });

    if (_canal == 'totp') {
      await Future.delayed(const Duration(milliseconds: 250));
      final esValido = TotpHelper.verifyCode(_totpSecret, codigo);
      if (!mounted) return;
      if (esValido) {
        await TotpHelper.marcarSincronizado(widget.usuario.email, true);
        if (!mounted) return;
        Sesion.instance.metodo = 'totp';
        Navigator.pop(context, true);
        return;
      }
      setState(() {
        _verificando = false;
        _error =
            'Código de Google Authenticator incorrecto o expirado. Verifica el código actual y que la hora de tu dispositivo sea automática.';
        _codigoCtrl.clear();
      });
      return;
    }

    final r = AuthService.instance.verificarOtpLogin(widget.usuario, codigo);
    if (!mounted) return;
    if (r.ok) {
      Sesion.instance.metodo = 'password';
      Navigator.pop(context, true);
      return;
    }
    setState(() {
      _verificando = false;
      _error = r.mensaje;
      _codigoCtrl.clear();
    });
    if (r.estado == EstadoVerificacion.agotado) {
      await Future.delayed(const Duration(seconds: 2));
      if (mounted) Navigator.pop(context, false);
    }
  }

  void _mostrarQrTotpModal() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
        title: Row(
          children: [
            Icon(Icons.qr_code_2_rounded, color: AppTheme.darkPink, size: 28),
            const SizedBox(width: 8),
            const Expanded(
              child: Text(
                'Vincular Google Authenticator',
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                '1. Abre Google Authenticator en tu teléfono.\n'
                '2. Toca el botón "+" → "Escanear un código QR".\n'
                '3. Apunta la cámara a este código QR:',
                style: TextStyle(fontSize: 12.5, height: 1.4),
              ),
              const SizedBox(height: 14),
              Center(
                child: Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: AppTheme.cardBorderPink, width: 1.8),
                  ),
                  child: QrImageView(
                    data: _otpAuthUri,
                    version: QrVersions.auto,
                    size: 190,
                    gapless: false,
                    errorCorrectionLevel: QrErrorCorrectLevel.M,
                    backgroundColor: Colors.white,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              ElevatedButton.icon(
                icon: const Icon(Icons.open_in_new_rounded, size: 17),
                label: const Text(
                  'Abrir en Google Authenticator',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                onPressed: _abrirEnGoogleAuthenticator,
              ),
              const SizedBox(height: 12),
              const Text(
                'O introduce esta clave manualmente:',
                style: TextStyle(fontSize: 12, color: Colors.grey),
              ),
              const SizedBox(height: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: AppTheme.softPinkBg,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppTheme.cardBorderPink),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: SelectableText(
                        TotpHelper.formatearSecreto(_totpSecret),
                        style: TextStyle(
                          fontFamily: 'monospace',
                          fontWeight: FontWeight.bold,
                          fontSize: 14,
                          letterSpacing: 1.3,
                          color: AppTheme.esOscuro ? Colors.white : AppTheme.textDark,
                        ),
                      ),
                    ),
                    IconButton(
                      icon: Icon(Icons.copy_rounded, color: AppTheme.darkPink),
                      tooltip: 'Copiar clave',
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: _totpSecret));
                        ScaffoldMessenger.of(context)
                          ..clearSnackBars()
                          ..showSnackBar(
                            const SnackBar(
                              content: Text('📋 Clave secreta copiada al portapapeles.'),
                              behavior: SnackBarBehavior.floating,
                              duration: Duration(seconds: 2),
                            ),
                          );
                      },
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Cuenta: ${widget.usuario.email} · Basada en tiempo (30 s)',
                style: const TextStyle(fontSize: 11.5, color: Colors.grey),
              ),
            ],
          ),
        ),
        actions: [
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Listo, ingresar código'),
          ),
        ],
      ),
    );
  }

  String get _tiempo =>
      '${_restante.inMinutes}:${(_restante.inSeconds % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final u = widget.usuario;
    final envio = _envio;
    final secRestantesTotp = TotpHelper.secondsRemaining();
    final oscuro = AppTheme.esOscuro;
    final textoPrincipal = oscuro ? Colors.white : AppTheme.textDark;

    return Scaffold(
      appBar: AppBar(title: const Text('Verificación en 2 pasos')),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const EncabezadoAuth(
                icono: Icons.verified_user_rounded,
                titulo: 'Confirma que eres tú',
                subtitulo:
                    'Tu contraseña es correcta. Elige cómo deseas recibir o ingresar tu código de 6 dígitos.',
              ),
              const SizedBox(height: 20),
              Text(
                'Método de verificación:',
                style: TextStyle(fontWeight: FontWeight.w600, color: textoPrincipal),
              ),
              const SizedBox(height: 8),

              // SegmentedButton de 3 opciones: Correo / SMS / Google Authenticator
              SegmentedButton<String>(
                segments: [
                  ButtonSegment(
                    value: 'email',
                    icon: const Icon(Icons.email_outlined, size: 18),
                    label: Text(u.emailOculto, overflow: TextOverflow.ellipsis),
                  ),
                  ButtonSegment(
                    value: 'sms',
                    enabled: u.tieneTelefono,
                    icon: const Icon(Icons.sms_outlined, size: 18),
                    label: Text(
                      u.tieneTelefono ? u.telefonoOculto : 'SMS',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const ButtonSegment(
                    value: 'totp',
                    icon: Icon(Icons.qr_code_2_rounded, size: 18),
                    label: Text('Authenticator', overflow: TextOverflow.ellipsis),
                  ),
                ],
                selected: {_canal},
                onSelectionChanged: (s) {
                  final nuevoCanal = s.first;
                  if (nuevoCanal != 'totp' && _segReenvio > 0 && nuevoCanal != _canal) {
                    mostrarMensaje(
                      context,
                      'Espera $_segReenvio s para pedir otro código.',
                      error: true,
                    );
                    return;
                  }
                  setState(() {
                    _canal = nuevoCanal;
                    _error = null;
                  });
                  AppSettings.instance.setCanal2fa(nuevoCanal);
                  if (nuevoCanal != 'totp') {
                    _enviar();
                  }
                },
                showSelectedIcon: false,
              ),
              const SizedBox(height: 16),

              // ─── VISTA CUANDO EL CANAL ES GOOGLE AUTHENTICATOR ──────────
              if (_canal == 'totp') ...[
                Card(
                  elevation: 2,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            CircleAvatar(
                              radius: 20,
                              backgroundColor: AppTheme.primaryPink.withValues(alpha: 0.2),
                              child: Icon(Icons.security_rounded, color: AppTheme.darkPink),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Google Authenticator',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 15.5,
                                      color: textoPrincipal,
                                    ),
                                  ),
                                  Text(
                                    _totpSincronizado
                                        ? 'Sincronizado · Ingresa el código de tu app'
                                        : 'Escanea el QR para sincronizar con tu app de Google',
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 12, color: Colors.grey),
                                  ),
                                ],
                              ),
                            ),
                            IconButton(
                              icon: Icon(Icons.qr_code_scanner_rounded, color: AppTheme.darkPink),
                              tooltip: 'Ver código QR ampliado',
                              onPressed: _mostrarQrTotpModal,
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),

                        // Temporizador de ciclo de 30 segundos
                        Row(
                          children: [
                            Icon(
                              Icons.timer_outlined,
                              size: 16,
                              color: secRestantesTotp <= 6 ? Colors.red : AppTheme.darkPink,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                'El código en Google Authenticator cambia en $secRestantesTotp s',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: secRestantesTotp <= 6 ? Colors.red : Colors.grey[600],
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: LinearProgressIndicator(
                            value: secRestantesTotp / 30.0,
                            minHeight: 5,
                            backgroundColor: AppTheme.cardBorderPink,
                            valueColor: AlwaysStoppedAnimation<Color>(
                              secRestantesTotp <= 6 ? Colors.red : AppTheme.darkPink,
                            ),
                          ),
                        ),

                        // Código QR escaneable en línea (visible si aún no se sincroniza o si el usuario lo expande)
                        if (_mostrarQrEnLinea) ...[
                          const Divider(height: 24),
                          Center(
                            child: Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(16),
                                border: Border.all(
                                  color: AppTheme.cardBorderPink,
                                  width: 1.6,
                                ),
                              ),
                              child: QrImageView(
                                data: _otpAuthUri,
                                version: QrVersions.auto,
                                size: 176,
                                gapless: false,
                                errorCorrectionLevel: QrErrorCorrectLevel.M,
                                backgroundColor: Colors.white,
                              ),
                            ),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            'Escanea este QR en Google Authenticator o presiona el botón para abrir tu app.',
                            textAlign: TextAlign.center,
                            style: TextStyle(fontSize: 12, color: Colors.grey[600]),
                          ),
                          const SizedBox(height: 10),
                          ElevatedButton.icon(
                            icon: const Icon(Icons.open_in_new_rounded, size: 18),
                            label: const Text(
                              'Sincronizar con Google Authenticator',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            onPressed: _abrirEnGoogleAuthenticator,
                          ),
                        ],

                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton.icon(
                                icon: Icon(
                                  _mostrarQrEnLinea
                                      ? Icons.visibility_off_outlined
                                      : Icons.qr_code_2_rounded,
                                  size: 18,
                                ),
                                label: Text(
                                  _mostrarQrEnLinea ? 'Ocultar QR' : 'Mostrar QR',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                onPressed: () => setState(
                                  () => _mostrarQrEnLinea = !_mostrarQrEnLinea,
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: OutlinedButton.icon(
                                icon: const Icon(Icons.key_rounded, size: 18),
                                label: const Text(
                                  'Clave manual',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                onPressed: _mostrarQrTotpModal,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ] else if (_enviando) ...[
                const Center(
                  child: Padding(
                    padding: EdgeInsets.all(24),
                    child: CircularProgressIndicator(),
                  ),
                )
              ] else if (envio != null) ...[
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Row(
                      children: [
                        Icon(
                          envio.canal == CanalOtp.sms
                              ? Icons.sms_rounded
                              : Icons.mark_email_read_rounded,
                          color: AppTheme.darkPink,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            envio.enviado
                                ? 'Código enviado a ${envio.destinoOculto}'
                                : 'Código generado para ${envio.destinoOculto}',
                            style: TextStyle(color: textoPrincipal),
                          ),
                        ),
                        Text(
                          _restante == Duration.zero ? 'Vencido' : _tiempo,
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            color: _restante.inSeconds < 30
                                ? Colors.red
                                : AppTheme.darkPink,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (envio.codigoDemo case final demo?) ...[
                  const SizedBox(height: 8),
                  DemoCodigoBanner(
                    codigo: demo,
                    canal: envio.canal == CanalOtp.sms ? 'SMS' : 'correo',
                    onUsar: () => setState(() => _codigoCtrl.text = demo),
                  ),
                ],
              ],

              const SizedBox(height: 16),
              CodigoField(controller: _codigoCtrl, onCompleto: (_) => _verificar()),
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(
                  _error!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.red),
                ),
              ],
              const SizedBox(height: 16),
              ElevatedButton.icon(
                onPressed: _verificando || _enviando ? null : _verificar,
                icon: const Icon(Icons.lock_open_rounded),
                label: const Text('Verificar y entrar'),
              ),
              if (_canal != 'totp') ...[
                const SizedBox(height: 8),
                TextButton.icon(
                  onPressed: _segReenvio > 0 || _enviando ? null : _enviar,
                  icon: const Icon(Icons.refresh_rounded),
                  label: Text(
                    _segReenvio > 0
                        ? 'Reenviar código en $_segReenvio s'
                        : 'Reenviar código',
                  ),
                ),
              ],
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text(
                  'Cancelar',
                  style: TextStyle(color: AppTheme.textMuted),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
