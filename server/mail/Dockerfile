# Nothing to install: Python has all it needs.
FROM python:3.13-slim-bookworm
COPY mail.py /app/mail.py
WORKDIR /tmp
CMD ["python", "-I", "-u", "/app/mail.py"]
