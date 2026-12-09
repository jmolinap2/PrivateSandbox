# Private Sandbox

Private Sandbox es una aplicación Android para guardar archivos en una bóveda privada cifrada, organizarlos y consultarlos desde la aplicación. El repositorio también incluye un complemento de escritorio para Windows y un servidor WebDAV de referencia para sincronizar datos cifrados entre dispositivos.

## Funcionalidades

- Importación y exportación de archivos, con opciones para gestionar los originales.
- Organización mediante carpetas, etiquetas, colecciones, álbumes y papelera.
- Visores y reproductores para imágenes, video, audio y PDF.
- Bloqueo con PIN, autenticación biométrica y bloqueo automático configurable.
- Copias de seguridad cifradas y recuperación de la bóveda.
- Sincronización por WebDAV y compartición mediante paquetes cifrados o enlaces temporales.

La aplicación cifra los datos antes de enviarlos al servidor de sincronización. La integración multidispositivo y algunos flujos de recuperación aún necesitan validación adicional en dispositivos reales. Consulta el [estado de las fases 3 y 4](ESTADO_FASES_3_4.md) para conocer el alcance y los pendientes registrados; es un informe con fecha de corte del 27 de julio de 2026, no una certificación del estado actual.

## Componentes

| Ruta | Descripción |
| --- | --- |
| [apps/mobile_flutter](apps/mobile_flutter/README.md) | Aplicación Flutter para Android. |
| [apps/desktop_companion_flutter](apps/desktop_companion_flutter/README.md) | Complemento Windows para emparejamiento, catálogo remoto y descarga de contenido cifrado. |
| [services/self_hosted_dav](services/self_hosted_dav/README.md) | Servidor WebDAV autohospedado para almacenar datos cifrados. |
| [PLAN.md](PLAN.md) | Visión y plan de desarrollo del proyecto. |

El complemento de escritorio todavía no descifra ni reproduce el contenido descargado. Reutiliza el núcleo de sincronización de la aplicación móvil.

## Instalar la aplicación Android

El APK publicado está disponible en [GitHub Releases](https://github.com/jmolinap2/PrivateSandbox/releases/latest). La configuración de Android exige al menos la API 23; el mínimo efectivo también depende de la versión de Flutter utilizada. Para actualizar una instalación existente, Android requiere que el APK nuevo esté firmado con la misma clave que el instalado.

## Desarrollo

La configuración utilizada por el repositorio requiere Flutter 3.44, Dart 3.12.2, Android SDK y JDK 17. El flujo de publicación usa Flutter 3.44.4. Para compilar el complemento Windows también se necesita Visual Studio con desarrollo de escritorio en C++ y C++ ATL.

Ejecuta los comandos de cada componente desde su directorio:

### Aplicación Android

```sh
cd apps/mobile_flutter
flutter pub get
flutter analyze
flutter test
flutter build apk --debug
```

El APK de depuración queda en `build/app/outputs/flutter-apk/app-debug.apk`. Para instalarlo desde Flutter, conecta un dispositivo Android y ejecuta `flutter run` desde ese mismo directorio.

### Complemento Windows

```sh
cd apps/desktop_companion_flutter
flutter pub get
flutter analyze
flutter test
flutter build windows --release
```

El resultado se genera en `build/windows/x64/runner/Release/`. Para distribuirlo se necesita la carpeta completa, incluidas sus DLL.

### Servidor WebDAV

```sh
cd services/self_hosted_dav
dart pub get
dart analyze
dart test
```

Para configurar credenciales, TLS y almacenamiento, consulta la [guía del servidor](services/self_hosted_dav/README.md). El servidor exige TLS, salvo HTTP en loopback para pruebas.

## Publicación y firma

El [flujo de GitHub Actions](.github/workflows/release.yml) compila un APK Android ARM64 y actualiza el release `latest` cuando un push a `master` cambia la aplicación móvil o el propio flujo. Para conservar la compatibilidad con instalaciones existentes, usa un keystore de depuración proporcionado mediante el secreto `ANDROID_DEBUG_KEYSTORE_B64`; la configuración actual de Gradle firma `release` con la configuración de depuración. Una distribución de producción necesita configurar y administrar una clave de firma de producción apropiada.

No incluyas claves, contraseñas ni archivos de bóvedas en el repositorio.
