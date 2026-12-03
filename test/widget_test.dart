import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_app/controllers/saldo_proveedor_controller.dart';
import 'package:flutter_app/models/gestopago_models.dart';
import 'package:flutter_app/services/security_service.dart';
import 'package:flutter_app/services/totp_helper.dart';
import 'package:flutter_app/services/usuario_service.dart';
import 'package:flutter_app/services/xml_parser_service.dart';

void main() {
  group('Política de contraseñas por rol', () {
    test('el administrador exige contraseña más fuerte', () {
      expect(PoliticaRol.admin.validarPassword('password123'), isNotNull);
      expect(PoliticaRol.admin.validarPassword('Segura#2026x'), isNull);
    });

    test('el comprador acepta letras y números', () {
      expect(PoliticaRol.lector.validarPassword('password123'), isNull);
      expect(PoliticaRol.lector.validarPassword('corta1'), isNotNull);
    });
  });

  test('los códigos OTP tienen 6 dígitos', () {
    final c = SecurityService.generarCodigo();
    expect(c.length, 6);
    expect(SecurityService.compararCodigo(c, SecurityService.hashCodigo(c)), isTrue);
  });

  group('GestoPago XML Parser y Bolsa de Saldo', () {
    test('parsea nodos <P> y clasifica por idCatTipoServicio', () {
      const sampleXml = '''
      <PRODUCTOS>
        <P servicio="Telcel" producto="Recarga Telcel \$100" idServicio="1" idProducto="103" idCatTipoServicio="13" tipoFront="1" hasDigitoVerificador="false" precio="100.00" showAyuda="false" tipoReferencia="n">Leyenda Telcel</P>
        <P servicio="CFE" producto="CFE Luz" idServicio="10" idProducto="1001" idCatTipoServicio="5" tipoFront="2" hasDigitoVerificador="true" precio="0.00" showAyuda="true" tipoReferencia="a">Leyenda CFE</P>
        <P servicio="Netflix" producto="PIN Netflix \$300" idServicio="20" idProducto="2002" idCatTipoServicio="10" tipoFront="1" hasDigitoVerificador="false" precio="300.00" showAyuda="false" tipoReferencia="a">Leyenda Netflix</P>
      </PRODUCTOS>
      ''';

      final items = XmlParserService.instance.parseProductListXml(sampleXml);
      expect(items.length, 3);
      expect(items[0].categoria, CategoriaGestoPago.recargas);
      expect(items[1].categoria, CategoriaGestoPago.servicios);
      expect(items[2].categoria, CategoriaGestoPago.pines);
      expect(items[2].legend, 'Leyenda Netflix');
    });

    test('extrae leyenda del producto desde <P>, <LEGEND> y atributo legend', () {
      const xmlMixto = '''
      <PRODUCTOS>
        <P servicio="JMAS Chihuahua" producto="JMAS Agua" idServicio="15" idProducto="1503" idCatTipoServicio="15">Comunicate al 073 para aclaraciones.</P>
        <P servicio="CFE" producto="CFE Luz" idServicio="10" idProducto="1001" idCatTipoServicio="5"><LEGEND>Aclaraciones CFE al 071.</LEGEND></P>
        <P servicio="Telmex" producto="Telmex" idServicio="9" idProducto="901" idCatTipoServicio="9" legend="Dudas al 800 123 2222." />
      </PRODUCTOS>
      ''';

      final items = XmlParserService.instance.parseProductListXml(xmlMixto);
      expect(items.length, 3);
      expect(items[0].legend, 'Comunicate al 073 para aclaraciones.');
      expect(items[1].legend, 'Aclaraciones CFE al 071.');
      expect(items[2].legend, 'Dudas al 800 123 2222.');
    });

    test('SaldoProveedorController inicia en \$2,500.00, abona, descuenta + comisión y simula \$0.00', () async {
      SharedPreferences.setMockInitialValues({});
      final ctrl = SaldoProveedorController.instance;
      await ctrl.reiniciarSaldoDemo();
      expect(ctrl.saldo, 2500.00);

      await ctrl.descontarSaldo(
        monto: 100.00,
        concepto: 'Recarga Telcel \$100',
        folioOficial: 'GP-AUTH-123456',
        metodoPago: 'Saldo GestoPago',
      );
      // 2500 - 100 + 2.50 de comisión = 2402.50
      expect(ctrl.saldo, 2402.50);

      await ctrl.simularSaldoCero();
      expect(ctrl.saldo, 0.00);
      expect(ctrl.cuentaConFondosSuficientes(50.0), isFalse);
    });
  });

  group('Google Authenticator (TOTP RFC 6238 + QR)', () {
    test('genera códigos exactos según vectores RFC 6238 SHA-1', () {
      // Secreto estándar RFC 6238 ("12345678901234567890" en Base32)
      const rfcSecret = 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ';
      final t1 = DateTime.fromMillisecondsSinceEpoch(59 * 1000, isUtc: true);
      final t2 = DateTime.fromMillisecondsSinceEpoch(1111111109 * 1000, isUtc: true);

      expect(TotpHelper.generateCode(rfcSecret, time: t1), '287082');
      expect(TotpHelper.generateCode(rfcSecret, time: t2), '081804');
      expect(TotpHelper.verifyCode(rfcSecret, '287082', time: t1), isTrue);
      expect(TotpHelper.verifyCode(rfcSecret, '000000', time: t1), isFalse);
    });

    test('construye URI otpauth:// válida para QR de Google Authenticator', () {
      final secret = TotpHelper.generarSecretoAleatorio();
      expect(secret.length, 32);
      expect(RegExp(r'^[A-Z2-7]{32}$').hasMatch(secret), isTrue);

      final uri = TotpHelper.getOtpAuthUri(
        'usuario@gmail.com',
        secret,
        issuer: 'Mi Tiendita',
      );
      expect(uri.startsWith('otpauth://totp/Mi%20Tiendita:usuario%40gmail.com?'), isTrue);
      expect(uri.contains('secret=$secret'), isTrue);
      expect(uri.contains('issuer=Mi%20Tiendita'), isTrue);
      expect(uri.contains('algorithm=SHA1&digits=6&period=30'), isTrue);
    });

    test('persiste secreto, regenera y controla estado de sincronización', () async {
      SharedPreferences.setMockInitialValues({});
      const email = 'prueba.auth@gmail.com';

      expect(await TotpHelper.estaSincronizado(email), isFalse);
      final inicial = await TotpHelper.obtenerSecreto(email);
      expect(inicial.isNotEmpty, isTrue);

      await TotpHelper.marcarSincronizado(email, true);
      expect(await TotpHelper.estaSincronizado(email), isTrue);

      final nuevo = await TotpHelper.regenerarSecreto(email);
      expect(nuevo, isNot(inicial));
      expect(await TotpHelper.obtenerSecreto(email), nuevo);
      expect(await TotpHelper.estaSincronizado(email), isFalse);
    });
  });

  group('Validaciones de longitud de usuario', () {
    test('nombre acepta hasta 108 caracteres y rechaza 109', () {
      expect(UsuarioService.validarNombres('A' * 108), isNull);
      expect(UsuarioService.validarNombres('A' * 109), isNotNull);
    });

    test('apellidos aceptan hasta 36 caracteres y rechazan 37', () {
      expect(UsuarioService.validarApellidoPaterno('P' * 36), isNull);
      expect(UsuarioService.validarApellidoPaterno('P' * 37), isNotNull);
      expect(UsuarioService.validarApellidoMaterno(''), isNull);
      expect(UsuarioService.validarApellidoMaterno('M' * 36), isNull);
      expect(UsuarioService.validarApellidoMaterno('M' * 37), isNotNull);
    });

    test('correo acepta hasta 30 caracteres y rechaza 31+', () {
      expect(UsuarioService.validarEmail('karladiazgonzalez488@gmail.com'), isNull);
      expect(UsuarioService.validarEmail('karladiazgonzalez4881@gmail.com'), isNotNull);
    });
  });
}
