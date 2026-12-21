terraform {
  required_version = ">= 1.5.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

# Ubuntu AMI
data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720109477"] # Canonical

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"]
  }
}

resource "aws_key_pair" "lab_key" {
  key_name   = "cdc-lab-key"
  public_key = file(pathexpand(var.public_key_path))
}

# --- VPC ---
resource "aws_vpc" "cdc_vpc" {
  cidr_block           = "10.10.0.0/16"
  enable_dns_hostnames = true
  enable_dns_support   = true
  tags                 = { Name = "cdc-lab-vpc" }
}

resource "aws_internet_gateway" "igw" {
  vpc_id = aws_vpc.cdc_vpc.id
  tags   = { Name = "cdc-lab-igw" }
}

resource "aws_subnet" "public_a" {
  vpc_id                  = aws_vpc.cdc_vpc.id
  cidr_block              = "10.10.1.0/24"
  availability_zone       = "${var.aws_region}a"
  map_public_ip_on_launch = true
  tags                    = { Name = "cdc-lab-public-a" }
}

resource "aws_route_table" "public_rt" {
  vpc_id = aws_vpc.cdc_vpc.id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.igw.id
  }
}

resource "aws_route_table_association" "public_assoc" {
  subnet_id      = aws_subnet.public_a.id
  route_table_id = aws_route_table.public_rt.id
}

# --- TURVAGRUPP (Security Group) ---
resource "aws_security_group" "cdc_sg" {
  name        = "cdc-lab-sg"
  description = "Allow SSH from my IP and all internal traffic between nodes"
  vpc_id      = aws_vpc.cdc_vpc.id

  ingress {
    description = "SSH from my IP only"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [local.my_ip_cidr]
  }

  ingress {
    description = "Internal traffic between nodes"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    self        = true
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# Ühine bootstrap skript (2GB swap + Docker + Docker Compose)
locals {
  base_user_data = <<-EOF
    #!/bin/bash
    set -e
    fallocate -l 2G /swapfile
    chmod 600 /swapfile
    mkswap /swapfile
    swapon /swapfile
    echo '/swapfile none swap sw 0 0' >> /etc/fstab

    apt-get update
    apt-get install -y docker.io docker-compose-v2 jq
    systemctl enable --now docker
    usermod -aG docker ubuntu
  EOF
}

# --- Source DB ---
resource "aws_instance" "db_sources" {
  ami                    = data.aws_ami.ubuntu.id
  instance_type          = "t3.micro" # Free-tier
  subnet_id              = aws_subnet.public_a.id
  vpc_security_group_ids = [aws_security_group.cdc_sg.id]
  key_name               = aws_key_pair.lab_key.key_name
  private_ip             = "10.10.1.10"

  root_block_device {
    volume_size = 20
    volume_type = "gp3"
    tags        = { Name = "db_sources-root" }
  }

  user_data = <<-EOF
    ${local.base_user_data}
    set -euo pipefail

    mkdir -p /opt/databases
    cat << 'COMPOSE' > /opt/databases/docker-compose.yml
    services:
      mariadb:
        image: mariadb:11.4
        container_name: mariadb-src
        restart: always
        ports:
          - "3306:3306"
        environment:
          MARIADB_ROOT_PASSWORD: ${var.db_root_password}
          MARIADB_DATABASE: fintech_db
        command: >
          --event_scheduler=ON
          --server-id=101
          --log-bin=mysql-bin
          --binlog-format=ROW
          --binlog-row-image=FULL
          --gtid-strict-mode=1
        volumes:
          - mariadb_data:/var/lib/mysql
    volumes:
      mariadb_data:
    COMPOSE

    docker compose -f /opt/databases/docker-compose.yml up -d

    # Wait for MariaDB to be ready to accept queries
    echo Waiting for MariaDB to be ready to accept queries

    for i in $(seq 1 60); do
      echo .
      if docker exec mariadb-src mariadb -uroot -p"${var.db_root_password}" -e "SELECT 1" >/dev/null 2>&1; then
        echo MariaDB is ready to accept queries.
        break
      fi
      sleep 2
    done

    docker exec -i mariadb-src mariadb -uroot -p"${var.db_root_password}" << 'SQLSQLSQL'
    CREATE USER IF NOT EXISTS 'debezium'@'%' IDENTIFIED BY '${var.debezium_password}';
    GRANT SELECT, RELOAD, SHOW DATABASES, REPLICATION SLAVE, REPLICATION CLIENT ON *.* TO 'debezium'@'%';
    FLUSH PRIVILEGES;

    USE fintech_db;
    CREATE TABLE IF NOT EXISTS loans (
      id INT PRIMARY KEY AUTO_INCREMENT,
      customer_id INT NOT NULL,
      amount DECIMAL(10, 2) NOT NULL,
      status VARCHAR(20) NOT NULL,
      updated_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP
    );

    INSERT INTO loans (customer_id, amount, status) VALUES
      (1001, 1500.00, 'PENDING'),
      (1002, 3200.50, 'APPROVED');

    DELIMITER ;;
    DROP EVENT IF EXISTS event_activity;;
    CREATE EVENT event_activity ON SCHEDULE EVERY 1 SECOND STARTS CURRENT_TIMESTAMP + INTERVAL 1 SECOND
    ON COMPLETION PRESERVE COMMENT 'Some activity in DB.' DO
    BEGIN
      SET SESSION max_statement_time=0;
      INSERT INTO loans (customer_id, amount, status)
        VALUES (TRUNCATE(RAND()*10000,0)+1, TRUNCATE(RAND()*1000,0)*100, 'PENDING');
      DELETE FROM loans WHERE id < (SELECT max_id FROM (SELECT MAX(id) AS max_id FROM loans) AS t) - 1000;
    END;;
    DELIMITER ;
    SQLSQLSQL

    cd /opt
    rm -rf /opt/test_db
    git clone --depth 1 https://github.com/datacharmer/test_db.git
    docker cp /opt/test_db mariadb-src:/test_db
    rm -rf /opt/test_db

    docker exec -i mariadb-src bash -c "cd /test_db && mariadb -h 127.0.0.1 -P 3306 -u root -p'${var.db_root_password}' fintech_db < /test_db/employees.sql"
    docker exec mariadb-src rm -rf /test_db
  EOF

  tags = { Name = "cdc-db-sources" }
}

# --- CDC WORKER (Redpanda + Debezium Connect) ---
resource "aws_instance" "cdc_worker" {
  ami                    = data.aws_ami.ubuntu.id
  instance_type          = "t3.micro"
  subnet_id              = aws_subnet.public_a.id
  vpc_security_group_ids = [aws_security_group.cdc_sg.id]
  key_name               = aws_key_pair.lab_key.key_name
  private_ip             = "10.10.1.20"

  root_block_device {
    volume_size = 20
    volume_type = "gp3"
    tags        = { Name = "cdc-worker-root" }
  }

  user_data = <<-EOF
    ${local.base_user_data}
    set -euo pipefail

    mkdir -p /opt/cdc
    cat << 'COMPOSE' > /opt/cdc/docker-compose.yml
    services:
      redpanda:
        image: docker.redpanda.com/redpandadata/redpanda:v24.2.4
        container_name: redpanda
        restart: always
        command:
          - redpanda start
          - --smp 1
          - --memory 350M
          - --reserve-memory 0M
          - --overprovisioned
          - --node-id 0
          - --kafka-addr internal://0.0.0.0:9092,external://0.0.0.0:19092
          - --advertise-kafka-addr internal://10.10.1.20:9092,external://10.10.1.20:19092
        ports:
          - "9092:9092"
          - "19092:19092"
        volumes:
          - redpanda_data:/var/lib/redpanda/data
        logging:
          driver: json-file
          options:
            max-size: "200m"
            max-file: "5"

      connect:
        image: quay.io/debezium/connect:2.7.3.Final
        container_name: debezium-connect
        restart: always
        depends_on:
          - redpanda
        ports:
          - "8083:8083"
        volumes:
          - debezium_data:/kafka/data
        environment:
          BOOTSTRAP_SERVERS: 10.10.1.20:9092
          GROUP_ID: cdc-cluster
          CONFIG_STORAGE_TOPIC: _debezium_configs
          OFFSET_STORAGE_TOPIC: _debezium_offsets
          STATUS_STORAGE_TOPIC: _debezium_status
          KEY_CONVERTER: org.apache.kafka.connect.json.JsonConverter
          VALUE_CONVERTER: org.apache.kafka.connect.json.JsonConverter
          KEY_CONVERTER_SCHEMAS_ENABLE: "false"
          VALUE_CONVERTER_SCHEMAS_ENABLE: "false"
          HEAP_OPTS: "-Xms256m -Xmx512m"
        logging:
          driver: json-file
          options:
            max-size: "200m"
            max-file: "5"

    volumes:
      redpanda_data:
      debezium_data:
    COMPOSE

    docker compose -f /opt/cdc/docker-compose.yml up -d

    cat << 'SCRIPT' > /opt/cdc/create_mariadb_connector.sh
    #!/usr/bin/env bash
    set -euo pipefail

    CONNECT_URL="http://localhost:8083/connectors/"
    CONNECTOR_NAME="mariadb-fintech-connector"
    MAX_ATTEMPTS=60
    SLEEP_SECONDS=5

    # Oota, kuni Kafka Connect REST API vastab
    until curl -sf http://localhost:8083/ >/dev/null 2>&1; do
      echo "Ootan Kafka Connect API-t..."
      sleep "$SLEEP_SECONDS"
    done

    # Kui connector on juba olemas, lõpeta edukalt
    if curl -sf "http://localhost:8083/connectors/$${CONNECTOR_NAME}" >/dev/null 2>&1; then
      echo "Connector $${CONNECTOR_NAME} on juba olemas."
      exit 0
    fi

    PAYLOAD=$(cat << 'JSON'
    {
      "name": "mariadb-fintech-connector",
      "config": {
        "connector.class": "io.debezium.connector.mariadb.MariaDbConnector",
        "snapshot.mode": "initial",
        "tasks.max": "1",
        "database.hostname": "10.10.1.10",
        "database.port": "3306",
        "database.user": "debezium",
        "database.password": "${var.debezium_password}",
        "database.server.id": "184054",
        "database.ssl.mode": "required",
        "topic.prefix": "mariadb_src",
        "database.include.list": "fintech_db,employees",
        "schema.history.internal.kafka.bootstrap.servers": "10.10.1.20:9092",
        "schema.history.internal.kafka.topic": "_schema_history_mariadb",
        "transforms": "unwrap",
        "transforms.unwrap.type": "io.debezium.transforms.ExtractNewRecordState",
        "transforms.unwrap.drop.tombstones": "true",
        "transforms.unwrap.delete.handling.mode": "rewrite",
        "transforms.unwrap.add.fields": "op,source.ts_ms",
        "decimal.handling.mode": "string",
        "value.converter": "org.apache.kafka.connect.json.JsonConverter",
        "value.converter.schemas.enable": "false",
        "key.converter": "org.apache.kafka.connect.json.JsonConverter",
        "key.converter.schemas.enable": "false"
      }
    }
    JSON
    )

    attempt=1
    while [ "$attempt" -le "$MAX_ATTEMPTS" ]; do
      BODY_FILE=$(mktemp)
      HTTP_CODE=$(curl -sS -o "$BODY_FILE" -w "%%{http_code}" \
        -X POST \
        -H "Accept: application/json" \
        -H "Content-Type: application/json" \
        "$CONNECT_URL" \
        -d "$PAYLOAD" || true)

      if [ "$HTTP_CODE" -eq 201 ] || [ "$HTTP_CODE" -eq 200 ]; then
        echo "Connector $${CONNECTOR_NAME} loodud (HTTP $HTTP_CODE)."
        rm -f "$BODY_FILE"
        exit 0
      fi

      if [ "$HTTP_CODE" -eq 409 ]; then
        echo "Connector $${CONNECTOR_NAME} juba eksisteerib (HTTP 409)."
        rm -f "$BODY_FILE"
        exit 0
      fi

      echo "Katse $attempt/$MAX_ATTEMPTS ebaõnnestus (HTTP $HTTP_CODE): $(cat "$BODY_FILE")"
      rm -f "$BODY_FILE"
      attempt=$((attempt + 1))
      sleep "$SLEEP_SECONDS"
    done

    echo "Ei õnnestunud connectorit luua $MAX_ATTEMPTS katsega."
    exit 1
    SCRIPT

    chmod +x /opt/cdc/create_mariadb_connector.sh
    nohup /opt/cdc/create_mariadb_connector.sh > /var/log/create_mariadb_connector.log 2>&1 &
  EOF

  tags = { Name = "cdc-worker" }
}

# --- CLICKHOUSE Target DB ---
resource "aws_instance" "clickhouse" {
  ami                    = data.aws_ami.ubuntu.id
  instance_type          = "t3.micro"
  subnet_id              = aws_subnet.public_a.id
  vpc_security_group_ids = [aws_security_group.cdc_sg.id]
  key_name               = aws_key_pair.lab_key.key_name
  private_ip             = "10.10.1.30"

  root_block_device {
    volume_size = 20
    volume_type = "gp3"
    tags        = { Name = "cdc-clickhouse-root" }
  }

  user_data = <<-EOF
    ${local.base_user_data}
    set -euo pipefail

    mkdir -p /opt/clickhouse
    cat << 'COMPOSE' > /opt/clickhouse/docker-compose.yml
    services:
      clickhouse:
        image: clickhouse/clickhouse-server:26.11
        container_name: clickhouse-dw
        restart: always
        shm_size: "1gb"
        ulimits:
          nofile:
            soft: 262144
            hard: 262144
          nproc:
            soft: 65535
            hard: 65535
        ports:
          - "8123:8123"
          - "9000:9000"
        environment:
          CLICKHOUSE_DB: analytics
          CLICKHOUSE_USER: admin
          CLICKHOUSE_PASSWORD: ${var.ch_password}
          CLICKHOUSE_DEFAULT_ACCESS_MANAGEMENT: 1
        volumes:
          - ch_data:/var/lib/clickhouse
          - /opt/clickhouse/clickhouse_setup.sql:/docker-entrypoint-initdb.d/clickhouse_setup.sql:ro
    volumes:
      ch_data:
    COMPOSE

    cat << 'SQLSQLSQL' > /opt/clickhouse/clickhouse_setup.sql
    ${file("${path.module}/clickhouse_setup.sql")}
    SQLSQLSQL

    docker compose -f /opt/clickhouse/docker-compose.yml up -d

    # Oota, kuni ClickHouse HTTP API vastab
    for i in $(seq 1 60); do
      if curl -sf "http://127.0.0.1:8123/ping" >/dev/null 2>&1; then
        break
      fi
      sleep 2
    done

    docker exec -i clickhouse-dw clickhouse-client \
      --multiquery < /opt/clickhouse/clickhouse_setup.sql
  EOF

  tags = { Name = "cdc-clickhouse-dw" }
}

output "db_sources_public_ip" {
  value = aws_instance.db_sources.public_ip
}

output "cdc_worker_public_ip" {
  value = aws_instance.cdc_worker.public_ip
}

output "clickhouse_public_ip" {
  value = aws_instance.clickhouse.public_ip
}