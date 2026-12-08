# WHATCANICOOK

WHATCANICOOK es una aplicación móvil desarrollada con Flutter y Dart que ayuda a descubrir qué cocinar a partir de los ingredientes disponibles. La app está orientada a uso práctico: permite reconocer ingredientes desde una foto, confirmarlos manualmente y consultar recetas compatibles de un catálogo local verificado.

## Galería promocional

<p align="center">
  <img src="imagen1.png" alt="WHATCANICOOK - Pantalla promocional 1" width="260" />
  <img src="imagen2.png" alt="WHATCANICOOK - Pantalla promocional 2" width="260" />
  <img src="imagen3.png" alt="WHATCANICOOK - Pantalla promocional 3" width="260" />
</p>

<p align="center">
  <img src="imagen4.png" alt="WHATCANICOOK - Pantalla promocional 4" width="260" />
  <img src="imagen5.png" alt="WHATCANICOOK - Pantalla promocional 5" width="260" />
  <img src="imagen6.png" alt="WHATCANICOOK - Pantalla promocional 6" width="260" />
</p>

## Qué es WHATCANICOOK

WHATCANICOOK es una app de recetas con interfaz en español y diseño visual oscuro (estilo Dark Premium en tonos grafito y dorado). Su objetivo es reducir la duda diaria de "¿qué puedo cocinar?" usando ingredientes reales que el usuario tiene a la mano.

## Por qué se desarrolló

La aplicación se desarrolló como un proyecto práctico para resolver un problema cotidiano: muchas personas tienen ingredientes disponibles, pero no saben qué receta preparar con ellos. WHATCANICOOK combina una experiencia móvil simple con un catálogo de recetas verificadas y un apoyo opcional de IA para reconocer ingredientes desde imágenes.

## Problema que resuelve

- Aprovechar ingredientes disponibles antes de que se desperdicien.
- Facilitar la búsqueda de recetas sin depender de escribir consultas complejas.
- Ofrecer sugerencias basadas en coincidencias reales con un catálogo local.
- Permitir confirmar manualmente los ingredientes detectados por IA antes de usarlos.

## Principales funcionalidades

- **Reconocimiento visual de ingredientes por foto** (cámara o galería) mediante el backend Flask y Groq, cuando el backend está configurado.
- **Confirmación manual de ingredientes detectados**: el usuario puede revisar, editar, quitar o agregar ingredientes antes de continuar.
- **Catálogo local de recetas verificadas** incluido en la app (`assets/data/recipes.json`).
- **Búsqueda local de recetas por ingredientes disponibles** usando `RecipeMatcher` (sin depender de conexión para la búsqueda en el catálogo local).
- **Detalle de receta** con ingredientes, pasos, tiempos, porciones, dificultad e imagen.
- **Imágenes asociadas a recetas** (locales/remotas según el catálogo).
- **Favoritos** y **historial** con persistencia local.
- **Persistencia local** de datos de la app mediante SQLite (`sqflite`).
- **Configuración del backend** desde la app (URL del servidor) sin exponer claves API.

## Cómo funciona el reconocimiento de ingredientes

1. El usuario toma una foto o selecciona una imagen desde la galería.
2. La app envía la imagen al endpoint `POST /api/vision/ingredients` del backend Flask.
3. El backend usa la API de Groq (modelo configurable por `GROQ_MODEL`) para analizar la imagen y devolver ingredientes detectados en formato JSON.
4. La app muestra los ingredientes detectados como sugerencias.
5. El usuario confirma, corrige o agrega ingredientes manualmente antes de buscar recetas.

Notas importantes:
- La clave `GROQ_API_KEY` se configura **solo en el backend** (`backend/.env`) y nunca en la app Flutter.
- Si el backend no está configurado o no hay conexión, el usuario puede seguir agregando ingredientes manualmente.
- La IA puede cometer errores; por eso la confirmación manual es parte del flujo.

## Cómo funciona el catálogo de recetas

- El catálogo verificado está en `assets/data/recipes.json`.
- El catálogo de ingredientes canónicos está en `assets/data/ingredients.json`.
- Estado actual del catálogo en este repositorio: **130 recetas verificadas** y **89 ingredientes canónicos**.
- La búsqueda/generación de sugerencias en el flujo normal de la app se realiza localmente con `RecipeMatcher`, comparando ingredientes disponibles con el catálogo local.
- La generación local no depende de Groq ni de servicios externos para mostrar recetas del catálogo.
- El backend también expone endpoints de recetas (`/api/recipes`, `/api/recipes/<id>`) y un endpoint de generación (`/api/recipes/generate`) como servicio del backend; el flujo normal de la app usa el catálogo local.

## Tecnologías utilizadas

- **Frontend móvil:** Flutter, Dart
- **Estado/navegación/utilidades:** Riverpod, GoRouter, Google Fonts, SharedPreferences, HTTP
- **Persistencia local:** SQLite (`sqflite`, `path`)
- **Backend:** Python, Flask, Flask-CORS, python-dotenv, requests
- **IA (visión):** Groq API (solo en backend)
- **Pruebas:** `flutter_test` (Flutter) y `unittest` (Python)
- **CI/CD:** GitHub Actions (build/test/release Android)

## Requisitos previos

- Flutter SDK compatible con el proyecto (Dart SDK `^3.13.5`, ver `pubspec.yaml`).
- Android SDK / Android Studio para compilar APK Android.
- Python 3.10+ (recomendado) para ejecutar el backend.
- Una clave de Groq para habilitar el reconocimiento visual por foto (opcional para usar el catálogo local).

## Instalación de Flutter

1. Instala Flutter siguiendo la documentación oficial: https://docs.flutter.dev/get-started/install
2. Verifica la instalación:

```bash
flutter --version
flutter doctor
```

3. Instala dependencias del proyecto:

```bash
flutter pub get
```

## Configuración del backend

1. Entra a la carpeta del backend e instala dependencias:

```bash
cd backend
python -m venv .venv
```

En Windows (PowerShell):

```powershell
.\.venv\Scripts\Activate.ps1
pip install -r requirements.txt
```

2. Crea tu archivo local `.env` a partir del ejemplo:

```bash
copy .env.example .env
```

(en Linux/macOS: `cp .env.example .env`)

## Configuración segura de Groq

Edita `backend/.env` y configura tu clave local:

```env
GROQ_API_KEY=TU_CLAVE_LOCAL_DE_GROQ
GROQ_MODEL=meta-llama/llama-4-scout-17b-16e-instruct
CORS_ORIGINS=*
PORT=5000
FLASK_DEBUG=0
```

Recomendaciones de seguridad:
- **No** subas `backend/.env` a GitHub.
- **No** pongas la clave en el código Dart/Flutter.
- **No** compartas claves en capturas, commits o issues.
- `backend/.env.example` debe contener solo marcadores de posición.

## Cómo ejecutar la aplicación

### 1. Iniciar backend (opcional, necesario para reconocimiento por foto)

Desde `backend/` con el entorno virtual activo:

```bash
python app.py
```

El backend se inicia por defecto en `http://localhost:5000`.

### 2. Ejecutar Flutter

Desde la raíz del proyecto:

```bash
flutter run
```

Si usas un dispositivo físico, configura en la app la URL del backend accesible desde ese dispositivo (por ejemplo la IP local de tu PC).

## Cómo ejecutar las pruebas

### Flutter

```bash
flutter pub get
flutter analyze
flutter test
```

### Backend (Python)

Desde la raíz del proyecto (o desde `backend/` ajustando rutas), con el entorno del backend disponible:

```bash
python -m unittest discover -s backend -p "test_*.py"
```

## Cómo compilar el APK

```bash
flutter build apk --release
```

El APK generado por Flutter queda en:

`build/app/outputs/flutter-apk/app-release.apk`

## Cómo funciona GitHub Actions

El workflow `.github/workflows/android-release.yml` se ejecuta en pushes a `main` (y también manualmente con `workflow_dispatch`). El pipeline:

1. Configura Java y Flutter.
2. Ejecuta `flutter pub get`.
3. Ejecuta `flutter analyze`.
4. Ejecuta `flutter test`.
5. Compila el APK release (`flutter build apk --release`).
6. Renombra el APK a `WHATCANICOOK.apk`.
7. Publica/actualiza un GitHub Release y adjunta el APK.

Si falla el análisis, las pruebas o la compilación, no se publica un release válido.

## Cómo descargar la última versión

Descarga directa del último release:

[Descargar WHATCANICOOK.apk](https://github.com/josueresendez1607-create/WHATCAINICOOK/releases/latest/download/WHATCANICOOK.apk)

También puedes ver todos los releases en:
https://github.com/josueresendez1607-create/WHATCAINICOOK/releases

## Estructura de carpetas

```text
WHATCANICOOK/
├── android/                  # Configuración/proyecto Android
├── assets/
│   ├── data/                 # Catálogo local (recipes.json, ingredients.json)
│   ├── icon/                 # Iconos de la app
│   └── images/               # Imágenes de recetas/recursos
├── backend/                  # API Flask (visión, recetas, utilidades)
│   ├── app.py
│   ├── requirements.txt
│   ├── .env.example
│   └── test_app.py
├── lib/                      # Código Flutter (UI, modelos, servicios, providers)
├── test/                     # Pruebas Flutter
├── docs/                     # Documentación del proyecto
├── .github/workflows/        # CI/CD (GitHub Actions)
├── imagen1.png ... imagen6.png
├── pubspec.yaml
└── README.md
```

## Fuentes de información y documentación

- Flutter: https://docs.flutter.dev/
- Dart: https://dart.dev/guides
- Flask: https://flask.palletsprojects.com/
- Groq API Docs: https://console.groq.com/docs
- GitHub Actions: https://docs.github.com/actions
- GitHub Releases: https://docs.github.com/repositories/releasing-projects-on-github

## Nota sobre iOS

Este repositorio está configurado y automatizado para generar **APK Android**. No se afirma generación de IPA iOS porque eso requiere configuración/proyecto iOS válido y entorno/certificados de Apple (macOS/Xcode) que no forman parte de este flujo automatizado.
