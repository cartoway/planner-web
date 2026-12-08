ARG RUBY_IMAGE=3.3.14-alpine

FROM ruby:${RUBY_IMAGE}

ENTRYPOINT []
CMD ["/bin/bash"]

ARG RAILS_ENV
ARG NODE_ENV
ENV REDIS_HOST redis-cache

ENV NODE_OPTIONS=--openssl-legacy-provider

# Install development dependencies
RUN apk add --no-cache \
    bash \
    build-base \
    freetype \
    geos-dev \
    git \
    harfbuzz \
    icu-dev \
    imagemagick \
    imagemagick-heic \
    imagemagick-jpeg \
    imagemagick-webp \
    jemalloc-dev \
    libffi-dev \
    libxml2-dev \
    libxslt-dev \
    nodejs \
    postgresql-dev \
    postgresql-client \
    ttf-dejavu \
    tzdata \
    weasyprint \
    yarn \
    zlib-dev \
    vim \
    curl \
    wget

WORKDIR /srv/app

ADD ./package.json /srv/app/
RUN yarn install

ADD ./Gemfile /srv/app/
ADD ./Gemfile.lock /srv/app/

RUN bundle config git.allow_insecure true && \
    bundle install --full-index

ADD . /srv/app/

RUN chmod +x /srv/app/script/export_lookbook_visual_regression_report.rb && \
    find /srv/app/.devcontainer -maxdepth 1 -name '*.sh' -exec chmod +x {} +

# Build has no .env; ARG is available to RUN only (not baked into runtime ENV).
ARG SECRET_KEY_BASE=assets-precompile
RUN bundle exec rake i18n:js:export && \
    bundle exec rake assets:precompile API_DOC_MODE=true

VOLUME /srv/app/public/uploads
