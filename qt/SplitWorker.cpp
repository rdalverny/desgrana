// SPDX-FileCopyrightText: 2026 Romain d'Alverny
// SPDX-License-Identifier: MIT
#include "SplitWorker.hpp"
#include "include/desgrana_bridge.h"

SplitWorker::SplitWorker(Params p, QObject *parent)
    : QObject(parent), m_params(std::move(p)) {}

void SplitWorker::run() {
    char err[512] = {};
    int32_t silentSkipped = 0, keptMono = 0, keptStereo = 0;
    const QByteArray output = m_params.outputPath.toUtf8();
    const QByteArray prefix = m_params.prefix.toUtf8();
    int rc = desgrana_session_split(
        m_params.session.get(),
        output.constData(),
        m_params.prefix.isEmpty() ? nullptr : prefix.constData(),
        [](int32_t take, int32_t total, double fraction, void *ud) {
            auto *w = static_cast<SplitWorker *>(ud);
            emit w->progress(take, total, fraction);
        },
        this,
        &silentSkipped,
        &keptMono,
        &keptStereo,
        err, sizeof(err),
        m_params.report,
        nullptr, 0
    );
    if (rc == 0)
        emit done(static_cast<int>(silentSkipped),
                  static_cast<int>(keptMono),
                  static_cast<int>(keptStereo));
    else
        emit error(QString::fromUtf8(err));
}
