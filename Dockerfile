# Runs bin/push once and exits, for Cloud Run Jobs. Keep the Ruby version in
# step with .ruby-version (the Gemfile checks they match).

# Shared by both stages below, so the Ruby version is only set here.
FROM ruby:4.1.0-preview2-slim AS base

WORKDIR /app

ENV BUNDLE_WITHOUT="development:test" \
    BUNDLE_DEPLOYMENT="true" \
    BUNDLE_PATH="/usr/local/bundle"

# Build stage: gems such as json have C extensions, so this needs a compiler.
# The compiler stays here and never reaches the final image.
FROM base AS build

RUN apt-get update \
  && apt-get install --no-install-recommends -y build-essential \
  && rm -rf /var/lib/apt/lists/*

COPY .ruby-version Gemfile Gemfile.lock ./
RUN bundle install

# Final stage: only the runtime.
FROM base

# tzdata: Config.zone? validates HOME_TIMEZONE against /usr/share/zoneinfo,
# which slim images may not ship.
RUN apt-get update \
  && apt-get install --no-install-recommends -y tzdata ca-certificates \
  && rm -rf /var/lib/apt/lists/*

COPY --from=build /usr/local/bundle /usr/local/bundle
COPY .ruby-version Gemfile Gemfile.lock ./
COPY bin/push ./bin/push
COPY lib ./lib

RUN useradd --create-home runner
USER runner

ENTRYPOINT ["bin/push"]
