FROM ruby:3.4.5-slim-bookworm

RUN apt-get update \
  && apt-get install -y --no-install-recommends mdbtools build-essential \
  && rm -rf /var/lib/apt/lists/*

WORKDIR /app

COPY Gemfile Gemfile.lock ./
RUN bundle install --jobs 4

COPY . .

ENV RACK_ENV=production
# Render inyecta PORT; local/Docker usan 8080 por defecto.
ENV PORT=8080
EXPOSE 8080

CMD ["sh", "-c", "bundle exec puma -b tcp://0.0.0.0:${PORT:-8080} config.ru"]
