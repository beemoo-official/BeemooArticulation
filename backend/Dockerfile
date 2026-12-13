# BEEMOO backend (Django) for local development.
# Built and run by ../compose.yaml — see the instructions there.
FROM python:3.14-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1

WORKDIR /app

# Dependencies first, so code changes don't reinstall them
COPY requirements.txt .
RUN pip install -r requirements.txt

COPY . .

EXPOSE 8000
# 0.0.0.0 so the iPhone on the same network can reach it, not just the Mac
CMD ["python", "manage.py", "runserver", "0.0.0.0:8000"]
