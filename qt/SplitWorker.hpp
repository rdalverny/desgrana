// SPDX-FileCopyrightText: 2026 Romain d'Alverny
// SPDX-License-Identifier: MIT
#pragma once
#include <QObject>
#include <QString>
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

public slots:
    void run();

signals:
    void progress(int take, int total, double fraction);
    void done(int silentSkipped, int keptMono, int keptStereo);
    void error(const QString &msg);

private:
    Params m_params;
};
