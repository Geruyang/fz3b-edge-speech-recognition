#ifndef SANM_PS_TAIL_BIAS_H
#define SANM_PS_TAIL_BIAS_H

#include <pthread.h>
#include <stddef.h>
#include <stdlib.h>

#include "ctc_bias_data.h"

enum { CTC_CLASSES = 25055, CTC_MAX_WORKERS = 4 };

struct ctc_bias_pool {
    pthread_t thread[CTC_MAX_WORKERS - 1];
    pthread_mutex_t lock;
    pthread_cond_t wake, complete;
    float *logits;
    size_t rows;
    unsigned workers, active, epoch, index;
    int stopping;
};

static void ctc_pthread(int status) {
    if (status) abort();
}

static void ctc_add_slice(float *logits, size_t rows, unsigned worker, unsigned workers) {
    const size_t first = rows * worker / workers;
    const size_t last = rows * (worker + 1) / workers;
    for (size_t row = first; row < last; ++row) {
        float *out = logits + row * CTC_CLASSES;
        for (size_t token = 0; token < CTC_CLASSES; ++token)
            out[token] = ctc_bias[token] + out[token];
    }
}

static void *ctc_bias_worker(void *opaque) {
    struct ctc_bias_pool *pool = opaque;
    ctc_pthread(pthread_mutex_lock(&pool->lock));
    const unsigned index = ++pool->index;
    unsigned epoch = 0;
    for (;;) {
        while (epoch == pool->epoch && !pool->stopping)
            ctc_pthread(pthread_cond_wait(&pool->wake, &pool->lock));
        if (pool->stopping) break;
        epoch = pool->epoch;
        float *logits = pool->logits;
        const size_t rows = pool->rows;
        ctc_pthread(pthread_mutex_unlock(&pool->lock));
        ctc_add_slice(logits, rows, index, pool->workers);
        ctc_pthread(pthread_mutex_lock(&pool->lock));
        if (!--pool->active) ctc_pthread(pthread_cond_signal(&pool->complete));
    }
    ctc_pthread(pthread_mutex_unlock(&pool->lock));
    return NULL;
}

static void ctc_bias_start(struct ctc_bias_pool *pool, unsigned workers) {
    pool->workers = workers;
    ctc_pthread(pthread_mutex_init(&pool->lock, NULL));
    ctc_pthread(pthread_cond_init(&pool->wake, NULL));
    ctc_pthread(pthread_cond_init(&pool->complete, NULL));
    for (unsigned i = 0; i + 1 < workers; ++i)
        ctc_pthread(pthread_create(&pool->thread[i], NULL, ctc_bias_worker, pool));
}

static void ctc_bias_run(struct ctc_bias_pool *pool, float *logits, size_t rows) {
    if (rows < pool->workers || pool->workers == 1) {
        ctc_add_slice(logits, rows, 0, 1);
        return;
    }
    ctc_pthread(pthread_mutex_lock(&pool->lock));
    pool->logits = logits;
    pool->rows = rows;
    pool->active = pool->workers - 1;
    ++pool->epoch;
    ctc_pthread(pthread_cond_broadcast(&pool->wake));
    ctc_pthread(pthread_mutex_unlock(&pool->lock));
    ctc_add_slice(logits, rows, 0, pool->workers);
    ctc_pthread(pthread_mutex_lock(&pool->lock));
    while (pool->active) ctc_pthread(pthread_cond_wait(&pool->complete, &pool->lock));
    ctc_pthread(pthread_mutex_unlock(&pool->lock));
}

static void ctc_bias_stop(struct ctc_bias_pool *pool) {
    ctc_pthread(pthread_mutex_lock(&pool->lock));
    pool->stopping = 1;
    ctc_pthread(pthread_cond_broadcast(&pool->wake));
    ctc_pthread(pthread_mutex_unlock(&pool->lock));
    for (unsigned i = 0; i + 1 < pool->workers; ++i)
        ctc_pthread(pthread_join(pool->thread[i], NULL));
    ctc_pthread(pthread_cond_destroy(&pool->complete));
    ctc_pthread(pthread_cond_destroy(&pool->wake));
    ctc_pthread(pthread_mutex_destroy(&pool->lock));
}

#endif
