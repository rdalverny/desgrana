// SPDX-FileCopyrightText: 2026 Romain d'Alverny
// SPDX-License-Identifier: MIT
#pragma once
#include <QObject>
#include <QString>
#include <atomic>
#include <memory>
#include "include/desgrana_bridge.h"

class SplitWorker : public QObject {
    Q_OBJECT
public:
    struct Params {
        std::shared_ptr<desgrana_session> session;
        QString outputPath;
        QString prefix;
        desgrana_report report = DESGRANA_REPORT_NONE;
    };

    explicit SplitWorker(Params p, QObject *parent = nullptr);

    // Thread-safe: called from the UI thread while run() works.
    void cancel();

public slots:
    void run();

signals:
    void progress(int take, int total, double fraction);
    void done(int silentSkipped, int keptMono, int keptStereo);
    void cancelled();
    void error(const QString &msg);

private:
    Params m_params;
    std::atomic<bool> m_cancelled{false};
};
