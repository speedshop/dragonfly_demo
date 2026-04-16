FROM ruby:3.3.6-slim

WORKDIR /app

ENV BUNDLE_WITHOUT="development:test" \
    BUNDLE_JOBS=4 \
    BUNDLE_RETRY=3

RUN apt-get update -qq \
  && apt-get install -y --no-install-recommends build-essential ca-certificates curl \
  && rm -rf /var/lib/apt/lists/*

COPY Gemfile Gemfile.lock ./
RUN bundle install

COPY . .
RUN chmod +x bin/*

CMD ["bundle", "exec", "sidekiq", "-C", "config/sidekiq.yml", "-r", "./app/boot.rb"]
