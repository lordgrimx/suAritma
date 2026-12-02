#!/bin/bash

# Mızrak Su Arıtma Sistemleri - VDS Kurulum Scripti
# Bu script Ubuntu 20.04/22.04 ve Debian 10/11 için optimize edilmiştir

set -e

echo "🚀 Mızrak Su Arıtma Sistemleri VDS Kurulumuna Başlanıyor..."

# Renkli çıktı için
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

print_success() {
    echo -e "${GREEN}✅ $1${NC}"
}

print_info() {
    echo -e "${YELLOW}ℹ️  $1${NC}"
}

print_error() {
    echo -e "${RED}❌ $1${NC}"
}

# Uygulama root olarak çalışmamalı: ele geçirilirse tüm sunucu gider
APP_DIR=/home/deploy/apps/mizraksu
if [ "$(id -un)" != "deploy" ]; then
    print_error "Bu scripti sudo yetkili 'deploy' kullanıcısıyla çalıştırın."
    exit 1
fi
if [ -e "$APP_DIR" ]; then
    print_error "$APP_DIR zaten var. Bu script yalnızca ilk kurulum içindir."
    exit 1
fi

# Her kurulumda rastgele üretilir, sadece .env dosyasına yazılır
DB_PASSWORD=$(openssl rand -hex 24)
NEXTAUTH_SECRET=$(openssl rand -hex 32)
ADMIN_PASSWORD=$(openssl rand -hex 16)

# Sistem güncellemeleri
echo "📦 Sistem güncellemeleri yapılıyor..."
sudo apt update && sudo apt upgrade -y

# Gerekli paketler
echo "📦 Gerekli paketler kuruluyor..."
sudo apt install -y curl wget git unzip software-properties-common apt-transport-https ca-certificates gnupg lsb-release build-essential

# Node.js 24.x kurulumu
echo "🟢 Node.js 24.x kuruluyor..."
curl -fsSL https://deb.nodesource.com/setup_24.x | sudo -E bash -
sudo apt-get install -y nodejs

# PM2 kurulumu
echo "🔧 PM2 kuruluyor..."
sudo npm install -g pm2

# Nginx kurulumu
echo "🌐 Nginx kuruluyor..."
sudo apt install -y nginx

# PostgreSQL kurulumu
echo "🗄️  PostgreSQL kuruluyor..."
sudo apt install -y postgresql postgresql-contrib

# PostgreSQL servis başlatma ve enable etme
sudo systemctl start postgresql
sudo systemctl enable postgresql

# PostgreSQL kullanıcı ve veritabanı oluşturma
echo "🗄️  PostgreSQL veritabanı oluşturuluyor..."
echo "CREATE USER mizraksu WITH PASSWORD '$DB_PASSWORD';" | sudo -u postgres psql -v ON_ERROR_STOP=1
sudo -u postgres psql -c "CREATE DATABASE mizraksu OWNER mizraksu;"
sudo -u postgres psql -c "GRANT ALL PRIVILEGES ON DATABASE mizraksu TO mizraksu;"

# GitHub'dan projeyi çekme
echo "📥 Proje GitHub'dan çekiliyor..."
mkdir -p "$(dirname "$APP_DIR")"
git clone https://github.com/lordgrimx/suAritma.git "$APP_DIR"
cd "$APP_DIR"
print_success "Proje dosyaları başarıyla yüklendi!"

# Environment dosyası oluşturma
echo "⚙️  Environment dosyası oluşturuluyor..."
(umask 077 && cat > .env << EOF
# Database
DATABASE_URL="postgresql://mizraksu:${DB_PASSWORD}@localhost:5432/mizraksu"

# NextAuth
NEXTAUTH_SECRET="${NEXTAUTH_SECRET}"
NEXTAUTH_URL="https://mizraksuaritma.com.tr"

# Admin girişi
ADMIN_USERNAME="admin"
ADMIN_PASSWORD="${ADMIN_PASSWORD}"

# Site URL
NEXT_PUBLIC_SITE_URL="https://mizraksuaritma.com.tr"
EOF
)

print_success "Environment dosyası oluşturuldu!"
print_info "Şifreler rastgele üretildi: $APP_DIR/.env"

# Bağımlılıkları yükleme
# npm ci: package-lock.json'a birebir uyar (yarn, lock dosyasını ve overrides'ı yok sayar)
echo "📦 Bağımlılıklar yükleniyor..."
npm ci

# Prisma setup
echo "🗄️  Prisma setup yapılıyor..."
npx prisma generate
npx prisma db push

# Build işlemi
echo "🔨 Proje build ediliyor..."
npm run build

# PM2 başlatma (config repodaki ecosystem.config.cjs)
echo "🚀 PM2 ile uygulama başlatılıyor..."
pm2 start ecosystem.config.cjs
pm2 save
sudo env PATH="$PATH" pm2 startup systemd -u deploy --hp /home/deploy

# Nginx konfigürasyonu
echo "🌐 Nginx konfigürasyonu yapılıyor..."
sudo tee /etc/nginx/sites-available/mizraksu > /dev/null << 'EOF'
server {
    listen 80;
    server_name mizraksuaritma.com.tr www.mizraksuaritma.com.tr;  # Domain güncellendi

    # HTTP'den HTTPS'e yönlendirme (SSL kurduktan sonra)
    # return 301 https://$server_name$request_uri;

    location / {
        proxy_pass http://127.0.0.1:3000;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection 'upgrade';
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_cache_bypass $http_upgrade;
    }

    # Statik dosyalar için cache
    location ~* \.(js|css|png|jpg|jpeg|gif|ico|svg)$ {
        proxy_pass http://127.0.0.1:3000;
        expires 1y;
        add_header Cache-Control "public, immutable";
    }
}
EOF

# Site enable etme
sudo ln -sf /etc/nginx/sites-available/mizraksu /etc/nginx/sites-enabled/
sudo rm -f /etc/nginx/sites-enabled/default

# Nginx test ve restart
sudo nginx -t
sudo systemctl restart nginx
sudo systemctl enable nginx

# Firewall ayarları
echo "🔥 Firewall ayarları yapılıyor..."
sudo ufw allow ssh
sudo ufw allow 'Nginx Full'
sudo ufw --force enable

# SSL (Let's Encrypt) kurulumu - opsiyonel
echo "🔒 SSL kurulumu için certbot kuruluyor..."
sudo apt install -y certbot python3-certbot-nginx

print_success "Kurulum tamamlandı!"
print_info "SSL sertifikası almak için: sudo certbot --nginx -d mizraksuaritma.com.tr -d www.mizraksuaritma.com.tr"

echo ""
echo "🎉 Mızrak Su Arıtma Sistemleri başarıyla kuruldu!"
echo ""
echo "📋 Önemli Bilgiler:"
echo "   • Proje dizini: $APP_DIR"
echo "   • Veritabanı: PostgreSQL (şifre .env dosyasında)"
echo "   • Uygulama port: 3000 (PM2 ile çalışıyor)"
echo "   • Web server: Nginx (port 80/443)"
echo "   • PM2 durum: pm2 status"
echo "   • PM2 log: pm2 logs"
echo ""
echo "⚠️  Yapmanız gerekenler:"
echo "   1. Domain adresinizi Nginx konfigürasyonunda güncelleyin"
echo "   2. SSL sertifikası alın (sudo certbot --nginx -d mizraksuaritma.com.tr -d www.mizraksuaritma.com.tr)"
echo "   3. Admin şifresini $APP_DIR/.env dosyasından alın (giriş SSL kurulduktan sonra çalışır)"
echo ""
echo "🔧 Yönetim komutları:"
echo "   • PM2 restart: pm2 restart mizraksu-web"
echo "   • PM2 stop: pm2 stop mizraksu-web"
echo "   • PM2 logs: pm2 logs mizraksu-web"
echo "   • Nginx restart: sudo systemctl restart nginx"
echo "   • Veritabanı bağlantı: psql -h localhost -U mizraksu -d mizraksu"