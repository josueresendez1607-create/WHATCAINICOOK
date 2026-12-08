# WHATCANICOOK

**Descubre qué puedes cocinar con los ingredientes que ya tienes.**

WHATCANICOOK es una aplicación móvil desarrollada con Flutter y Dart que ayuda a descubrir recetas a partir de los ingredientes disponibles en casa. Su objetivo es reducir la dificultad de decidir qué cocinar, aprovechar mejor los alimentos y ofrecer recetas consultables desde un catálogo local.

La aplicación utiliza una interfaz **Dark Premium**, con tonos grafito y acentos dorados.

## Galería promocional

Conoce las principales ideas y funciones de WHATCANICOOK a través de estos diseños promocionales.

<p align="center">
  <img src="imagen1.png" alt="WHATCANICOOK - Presentación de la aplicación" width="260" />
  <img src="imagen2.png" alt="WHATCANICOOK - Escaneo de ingredientes con IA" width="260" />
  <img src="imagen3.png" alt="WHATCANICOOK - Exploración de recetas" width="260" />
</p>
<p align="center">
  <img src="imagen4.png" alt="WHATCANICOOK - Detalle y preparación de recetas" width="260" />
  <img src="imagen5.png" alt="WHATCANICOOK - Selección de ingredientes" width="260" />
  <img src="imagen6.png" alt="WHATCANICOOK - Promoción de la aplicación" width="260" />
</p>

## ¿Por qué se desarrolló?

La idea surge de una situación cotidiana: tener ingredientes en casa y no saber qué preparar con ellos. En lugar de depender de búsquedas manuales o de recetas inventadas, WHATCANICOOK permite registrar los ingredientes disponibles y encontrar coincidencias dentro de un catálogo de recetas verificadas.

## Funcionalidades

- Escaneo de ingredientes mediante cámara o galería, con reconocimiento visual a través del backend de IA cuando está configurado.
- Captura y edición manual de ingredientes.
- Catálogo local de ingredientes y recetas.
- Búsqueda de recetas compatibles según los ingredientes seleccionados.
- Priorización de resultados por coincidencia de ingredientes.
- Consulta de ingredientes faltantes, preparación y pasos de cada receta.
- Favoritos e historial guardados localmente.
- Imágenes de recetas y acceso a sus fuentes.
- Funcionamiento del catálogo y de la búsqueda local sin conexión al backend.

**Importante:** la búsqueda y selección local de recetas se realiza en el dispositivo. El reconocimiento visual de ingredientes requiere que el backend esté disponible y configurado.

## Estado y alcance de la versión

- El catálogo del repositorio contiene **130 recetas** en `assets/data/recipes.json`.
- Los ingredientes se cargan desde `assets/data/ingredients.json`.
- La aplicación móvil está configurada actualmente para Android.
- El repositorio contiene un backend Flask para los servicios de reconocimiento visual. En el código actual, el backend utiliza Gemini; su clave se configura únicamente en el servidor.
- No hay un proyecto nativo `ios/` en este repositorio, por lo que el flujo automático genera APK de Android y no IPA de iOS.

## Tecnologías utilizadas

### Aplicación móvil
- **Flutter y Dart:** interfaz y lógica de la aplicación.
- **Riverpod:** administración de estado.
- **SQLite / sqflite:** almacenamiento local.
- **shared_preferences:** preferencias locales.
- **image_picker:** selección o captura de imágenes.
- **http:** comunicación con el backend.
- **cached_network_image:** carga de imágenes remotas.
- **url_launcher:** apertura de enlaces externos.
- **share_plus:** compartir contenido.

### Backend
- **Python y Flask:** API para el reconocimiento visual.
- **Gemini:** análisis de imágenes cuando el backend tiene una clave configurada.
- **python-dotenv:** lectura de variables de entorno.
- **Flask-CORS:** configuración de solicitudes entre orígenes.

## Requisitos previos

Para desarrollar y compilar la aplicación necesitas:

- Git.
- Flutter SDK compatible con el rango indicado en `pubspec.yaml`.
- Dart incluido con Flutter.
- Android Studio o Android SDK.
- Un emulador Android o un dispositivo Android con depuración USB habilitada.

Para ejecutar el backend de reconocimiento visual también necesitas:

- Python 3.
- Las dependencias de `backend/requirements.txt`.
- Una clave de Gemini configurada localmente en `backend/.env`.

## Instalación y ejecución en Android

Clona el repositorio:

```bash
git clone https://github.com/josueresendez1607-create/WHATCAINICOOK.git
cd WHATCAINICOOK
```

Instala las dependencias de Flutter:

```bash
flutter pub get
```

Ejecuta el análisis y las pruebas:

```bash
flutter analyze
flutter test
```

Inicia la aplicación:

```bash
flutter run
```

También puedes descargar el APK más reciente desde [Releases](https://github.com/josueresendez1607-create/WHATCAINICOOK/releases/latest).

## Configurar el backend de reconocimiento visual

La aplicación no contiene la clave de IA. Esta permanece en el backend.

En Windows PowerShell, crea el archivo local de configuración:

```powershell
Copy-Item backend/.env.example backend/.env
```

Edita `backend/.env` y agrega tu clave de Gemini en la variable indicada por el archivo de ejemplo. No subas ese archivo a GitHub.

Instala las dependencias e inicia el servidor:

```powershell
cd backend
python -m venv .venv
.\.venv\Scripts\Activate.ps1
pip install -r requirements.txt
python app.py
```

En otra terminal, ejecuta Flutter indicando la dirección del backend:

```powershell
flutter run --dart-define=WHATCANICOOK_API_BASE_URL=http://127.0.0.1:5000
```

Para un emulador Android normalmente se utiliza `http://10.0.2.2:5000`. Para un teléfono físico, utiliza la dirección IP local de la computadora y asegúrate de que ambos dispositivos estén en la misma red.

Consulta [docs/API_SETUP.md](docs/API_SETUP.md) para la configuración detallada.

## Compilar la aplicación

Para generar un APK de producción:

```bash
flutter build apk --release
```

El archivo se genera en:

```text
build/app/outputs/flutter-apk/app-release.apk
```

Para compilar con una dirección específica del backend, agrega el parámetro `--dart-define` correspondiente al comando de compilación. No incluyas claves privadas en ese parámetro.

Más información: [docs/BUILD.md](docs/BUILD.md).

## Releases automáticos

El repositorio incluye un workflow de GitHub Actions que se ejecuta al hacer `push` a `main`. El flujo:

1. Instala Flutter.
2. Ejecuta `flutter pub get`.
3. Ejecuta `flutter analyze` y `flutter test`.
4. Compila el APK en modo release.
5. Publica el archivo como `WHATCANICOOK.apk` en un nuevo GitHub Release.

Enlace permanente para descargar el APK del último Release:

[Descargar WHATCANICOOK.apk](https://github.com/josueresendez1607-create/WHATCAINICOOK/releases/latest/download/WHATCANICOOK.apk)

También puedes consultar todos los lanzamientos en [GitHub Releases](https://github.com/josueresendez1607-create/WHATCAINICOOK/releases).

El repositorio actualmente está configurado para Android. Para generar un IPA se necesitaría incorporar y mantener el proyecto iOS, además de configurar firma y certificados de Apple en un runner macOS.

## Estructura del repositorio

```text
WHATCAINICOOK/
├── .github/
│   └── workflows/          Automatización de análisis, pruebas y Releases
├── android/                Configuración nativa de Android
├── assets/
│   ├── data/               Catálogos JSON de ingredientes y recetas
│   ├── icons/              Iconos de la aplicación
│   ├── images/             Imágenes utilizadas por la app
│   └── logos/              Logotipos
├── backend/                API Flask para reconocimiento visual
├── docs/                   Guías técnicas y fuentes
├── imagen1.png             Material promocional
├── imagen2.png             Material promocional
├── imagen3.png             Material promocional
├── imagen4.png             Material promocional
├── imagen5.png             Material promocional
├── imagen6.png             Material promocional
├── lib/                    Código Dart de la aplicación
├── test/                   Pruebas automatizadas de Flutter
├── tools/                  Herramientas auxiliares
├── pubspec.yaml            Dependencias y configuración Flutter
└── README.md               Documentación principal
```

## Fuentes y documentación adicional

- [Configuración de la API](docs/API_SETUP.md)
- [Compilación](docs/BUILD.md)
- [Fuentes del catálogo de recetas](docs/RECIPE_SOURCES.md)
- [Fuentes y licencias de imágenes](docs/IMAGE_SOURCES.md)

## Seguridad

- No subas `.env`, claves de API, keystores ni contraseñas al repositorio.
- La clave de Gemini debe permanecer únicamente en el backend.
- Los archivos de entorno de ejemplo deben contener marcadores de posición, nunca credenciales reales.
- Para servicios remotos de producción, utiliza HTTPS.
