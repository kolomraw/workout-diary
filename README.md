# Дневник тренировок (Flutter + FastAPI)

Сущности: Workout (тренировка) и Entry (упражнение). Учебные аккаунты: anna / anna123, boris / boris123.
Предметное правило (409): нельзя добавить одно упражнение дважды и больше 15 упражнений в тренировке.

## Сервер (PowerShell)
    cd backend
    python -m venv .venv
    .\.venv\Scripts\Activate.ps1
    pip install -r requirements.txt
    $env:DATABASE_URL="diary.db"
    uvicorn main:app --host 0.0.0.0 --port 8000
Документация: http://localhost:8000/docs

## Клиент
    flutter create --org com.example --project-name workout_diary flutter_app
    cd flutter_app
    flutter pub get
    flutter run

